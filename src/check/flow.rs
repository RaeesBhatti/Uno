//! Control-flow refinement (R-FLOW-REFINE) and dead conditions (R-FLOW-DEAD).
//!
//! Path facts are keyed by [`PathKey`] (variables, fields, const indices):
//!
//! - **Int facts** (`Zero` / `NonZero`) and **exact [`ConstValue`]s**
//! - **NotEqual** after `x != c` (true branch)
//! - **Payload** for Option/Result/user payload unwrap (codegen `.value`)
//!
//! **R-FLOW-DEAD (E0805):** always-true/false conditions; impossible match arms
//! when the scrutinee is a known constant.

use std::collections::{HashMap, HashSet};
use std::hash::{Hash, Hasher};

/// Spans of expressions that must emit `.value` (payload unwrap).
pub type PayloadUnwraps = HashSet<(u32, u32)>;

use crate::ast::{
    Arg, BinaryOp, Expr, ExprKind, Pattern, PatternKind, PatternLit, RecordFieldPattern, RecordItem,
    UnaryOp,
};

use super::env::type_shape_eq;
use super::ty::{AdtTable, CtorShape, Type, substitute_params};

// ── PathKey ────────────────────────────────────────────────────────────

/// Index key for path facts: const `xs[0]` / `d["k"]`, or dynamic `xs[i]`.
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub(crate) enum PathIndex {
    Int(i64),
    String(String),
    /// Index expression is itself a path (`xs[i]` when `i` is not yet const).
    Dyn(Box<PathKey>),
}

/// Access path for path facts and constants (`x`, `r.x`, `xs[0]`, `d["k"]`, `xs[i]`).
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub(crate) enum PathKey {
    Var(String),
    Field {
        base: Box<PathKey>,
        name: String,
    },
    Index {
        base: Box<PathKey>,
        index: PathIndex,
    },
}

impl PathKey {
    pub(crate) fn var(name: impl Into<String>) -> Self {
        PathKey::Var(name.into())
    }

    pub(crate) fn field(self, name: impl Into<String>) -> Self {
        PathKey::Field {
            base: Box::new(self),
            name: name.into(),
        }
    }

    pub(crate) fn index(self, index: PathIndex) -> Self {
        PathKey::Index {
            base: Box::new(self),
            index,
        }
    }
}

/// Best-effort path of an expression (var / field / index chain).
///
/// Dynamic indexes (`xs[i]`) use [`PathIndex::Dyn`] until `i` is a known
/// constant, then collapse to [`PathIndex::Int`] / [`PathIndex::String`].
pub(crate) fn expr_path(
    expr: &Expr,
    facts: &[HashMap<PathKey, PathFact>],
    consts: ConstScopesRef<'_>,
) -> Option<PathKey> {
    match &expr.kind {
        ExprKind::Var(n) => Some(PathKey::var(n.clone())),
        ExprKind::Field { base, name } => {
            let b = expr_path(base, facts, consts)?;
            Some(b.field(name.name.clone()))
        }
        ExprKind::Index { base, index } => {
            let b = expr_path(base, facts, consts)?;
            // Prefer const index (including when the index path is refined).
            if let Some(cv) = eval_const(index, facts, consts) {
                if let Some(pi) = path_index_from_const(&cv) {
                    return Some(b.index(pi));
                }
            }
            let ip = expr_path(index, facts, consts)?;
            if let Some(cv) = known_const_path(&ip, facts, consts) {
                if let Some(pi) = path_index_from_const(&cv) {
                    return Some(b.index(pi));
                }
            }
            Some(b.index(PathIndex::Dyn(Box::new(ip))))
        }
        _ => None,
    }
}

fn path_index_from_const(cv: &ConstValue) -> Option<PathIndex> {
    match cv {
        ConstValue::Int(i) => Some(PathIndex::Int(*i)),
        ConstValue::Fixed { value, .. } => Some(PathIndex::Int(*value)),
        ConstValue::String(s) => Some(PathIndex::String(s.clone())),
        _ => None,
    }
}

// ── ConstValue ─────────────────────────────────────────────────────────

/// Fixed-width integer brand for const identity (R-FLOW-DEAD).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub(crate) enum FixedWidth {
    U8,
    U16,
    U32,
    I32,
    UInt,
}

/// Closed constant tree for comparable values (R-FLOW-DEAD).
#[derive(Debug, Clone)]
pub(crate) enum ConstValue {
    Bool(bool),
    Int(i64),
    /// Finite floats only. Equality uses IEEE `==` (`0.0 == -0.0`).
    Float(f64),
    /// Fixed-width integer (`let a: U8 = 5`).
    Fixed { width: FixedWidth, value: i64 },
    String(String),
    Void,
    Ctor { tag: String, args: Vec<ConstValue> },
    Record(Vec<(String, ConstValue)>),
    List(Vec<ConstValue>),
    /// Dict literal entries (const keys + values).
    Dict(Vec<(ConstValue, ConstValue)>),
}

impl PartialEq for ConstValue {
    fn eq(&self, other: &Self) -> bool {
        self.eq_const(other)
    }
}

impl Eq for ConstValue {}

impl Hash for ConstValue {
    fn hash<H: Hasher>(&self, state: &mut H) {
        // Hash by *identity class* used in eq_const (numeric class, not variant).
        match self {
            ConstValue::Bool(b) => {
                0u8.hash(state);
                b.hash(state);
            }
            ConstValue::Int(n) | ConstValue::Fixed { value: n, .. } => {
                1u8.hash(state);
                n.hash(state);
            }
            ConstValue::Float(f) => {
                2u8.hash(state);
                // Canonicalize -0.0 with +0.0 for Hash/Eq consistency (IEEE ==).
                let bits = if *f == 0.0 {
                    0.0f64.to_bits()
                } else {
                    f.to_bits()
                };
                bits.hash(state);
            }
            ConstValue::String(s) => {
                3u8.hash(state);
                s.hash(state);
            }
            ConstValue::Void => 4u8.hash(state),
            ConstValue::Ctor { tag, args } => {
                5u8.hash(state);
                tag.hash(state);
                args.hash(state);
            }
            ConstValue::Record(fs) => {
                6u8.hash(state);
                fs.hash(state);
            }
            ConstValue::List(xs) => {
                7u8.hash(state);
                xs.hash(state);
            }
            ConstValue::Dict(es) => {
                8u8.hash(state);
                es.hash(state);
            }
        }
    }
}

impl ConstValue {
    /// Structural / numeric equality for R-FLOW-DEAD.
    ///
    /// Integers and fixed-width brands compare by **numeric value** (`U8(5) == 5`).
    /// Floats use IEEE `==` (so `0.0 == -0.0`).
    pub(crate) fn eq_const(&self, other: &ConstValue) -> bool {
        match (self, other) {
            (ConstValue::Bool(a), ConstValue::Bool(b)) => a == b,
            (ConstValue::String(a), ConstValue::String(b)) => a == b,
            (ConstValue::Void, ConstValue::Void) => true,
            (ConstValue::Float(a), ConstValue::Float(b)) => a == b,
            (
                ConstValue::Ctor { tag: t1, args: a1 },
                ConstValue::Ctor { tag: t2, args: a2 },
            ) => t1 == t2 && a1.len() == a2.len() && a1.iter().zip(a2).all(|(x, y)| x.eq_const(y)),
            (ConstValue::Record(fs1), ConstValue::Record(fs2)) => {
                if fs1.len() != fs2.len() {
                    return false;
                }
                for (n, v) in fs1 {
                    match fs2.iter().find(|(m, _)| m == n) {
                        Some((_, w)) if v.eq_const(w) => {}
                        _ => return false,
                    }
                }
                true
            }
            (ConstValue::List(xs), ConstValue::List(ys)) => {
                xs.len() == ys.len() && xs.iter().zip(ys).all(|(x, y)| x.eq_const(y))
            }
            (ConstValue::Dict(a), ConstValue::Dict(b)) => {
                if a.len() != b.len() {
                    return false;
                }
                for (k, v) in a {
                    match b.iter().find(|(k2, _)| k.eq_const(k2)) {
                        Some((_, w)) if v.eq_const(w) => {}
                        _ => return false,
                    }
                }
                true
            }
            _ => match (self.as_integer(), other.as_integer()) {
                (Some(a), Some(b)) => a == b,
                _ => false,
            },
        }
    }

    /// Display for diagnostics (scrutinee / arm messages).
    pub(crate) fn display(&self) -> String {
        match self {
            ConstValue::Bool(b) => b.to_string(),
            ConstValue::Int(n) => n.to_string(),
            ConstValue::Float(f) => format!("{f}"),
            ConstValue::Fixed { width, value } => {
                let w = match width {
                    FixedWidth::U8 => "U8",
                    FixedWidth::U16 => "U16",
                    FixedWidth::U32 => "U32",
                    FixedWidth::I32 => "I32",
                    FixedWidth::UInt => "UInt",
                };
                format!("{value} /* {w} */")
            }
            ConstValue::String(s) => format!("{s:?}"),
            ConstValue::Void => "void".into(),
            ConstValue::Ctor { tag, args } if args.is_empty() => tag.clone(),
            ConstValue::Ctor { tag, args } => {
                let inner = args
                    .iter()
                    .map(|a| a.display())
                    .collect::<Vec<_>>()
                    .join(", ");
                format!("{tag}({inner})")
            }
            ConstValue::Record(fs) => {
                let inner = fs
                    .iter()
                    .map(|(n, v)| format!("{n}: {}", v.display()))
                    .collect::<Vec<_>>()
                    .join(", ");
                format!("{{ {inner} }}")
            }
            ConstValue::List(xs) => {
                let inner = xs
                    .iter()
                    .map(|x| x.display())
                    .collect::<Vec<_>>()
                    .join(", ");
                format!("[{inner}]")
            }
            ConstValue::Dict(es) => {
                let inner = es
                    .iter()
                    .map(|(k, v)| format!("{}: {}", k.display(), v.display()))
                    .collect::<Vec<_>>()
                    .join(", ");
                format!("{{ {inner} }}")
            }
        }
    }

    pub(crate) fn to_bool(&self) -> Option<bool> {
        match self {
            ConstValue::Bool(b) => Some(*b),
            ConstValue::Ctor { tag, args } if tag == "None" && args.is_empty() => Some(false),
            ConstValue::Ctor { tag, args } if tag == "Some" && args.len() == 1 => Some(true),
            _ => None,
        }
    }

    /// Integer-family magnitude for zero-tests and cross-width eq.
    fn as_integer(&self) -> Option<i64> {
        match self {
            ConstValue::Int(n) => Some(*n),
            ConstValue::Fixed { value, .. } => Some(*value),
            _ => None,
        }
    }

    fn as_int_fact(&self) -> Option<IntFact> {
        match self.as_integer() {
            Some(0) => Some(IntFact::Zero),
            Some(_) => Some(IntFact::NonZero),
            None => match self {
                ConstValue::Float(f) if *f == 0.0 => Some(IntFact::Zero),
                ConstValue::Float(f) if f.is_finite() && *f != 0.0 => Some(IntFact::NonZero),
                _ => None,
            },
        }
    }

    fn as_number(&self) -> Option<f64> {
        match self {
            ConstValue::Int(n) => Some(*n as f64),
            ConstValue::Fixed { value, .. } => Some(*value as f64),
            ConstValue::Float(f) if f.is_finite() => Some(*f),
            _ => None,
        }
    }

    fn project_field(&self, name: &str) -> Option<ConstValue> {
        match self {
            ConstValue::Record(fs) => fs.iter().find(|(n, _)| n == name).map(|(_, v)| v.clone()),
            _ => None,
        }
    }

    fn project_index(&self, idx: &PathIndex) -> Option<ConstValue> {
        match (self, idx) {
            (ConstValue::List(xs), PathIndex::Int(i))
                if *i >= 0 && (*i as usize) < xs.len() =>
            {
                Some(xs[*i as usize].clone())
            }
            (ConstValue::Record(fs), PathIndex::String(s)) => {
                fs.iter().find(|(n, _)| n == s).map(|(_, v)| v.clone())
            }
            (ConstValue::Dict(es), idx) => {
                for (k, v) in es {
                    let hit = match (k, idx) {
                        (ConstValue::String(ks), PathIndex::String(s)) => ks == s,
                        (ConstValue::Int(ki), PathIndex::Int(i)) => ki == i,
                        (ConstValue::Fixed { value, .. }, PathIndex::Int(i)) => value == i,
                        _ => false,
                    };
                    if hit {
                        return Some(v.clone());
                    }
                }
                None
            }
            // Dyn indexes cannot project from a base const without resolving
            // the index path first (see known_const_path).
            (_, PathIndex::Dyn(_)) => None,
            _ => None,
        }
    }
}

/// Coerce a bare int/float const into a typed brand when the binding has a
/// fixed-width or float annotation.
pub(crate) fn coerce_const_to_type(cv: ConstValue, ty: &Type) -> ConstValue {
    match ty {
        Type::U8 => match cv {
            ConstValue::Int(n) => ConstValue::Fixed {
                width: FixedWidth::U8,
                value: n,
            },
            other => other,
        },
        Type::U16 => match cv {
            ConstValue::Int(n) => ConstValue::Fixed {
                width: FixedWidth::U16,
                value: n,
            },
            other => other,
        },
        Type::U32 => match cv {
            ConstValue::Int(n) => ConstValue::Fixed {
                width: FixedWidth::U32,
                value: n,
            },
            other => other,
        },
        Type::I32 => match cv {
            ConstValue::Int(n) => ConstValue::Fixed {
                width: FixedWidth::I32,
                value: n,
            },
            other => other,
        },
        Type::UInt => match cv {
            ConstValue::Int(n) => ConstValue::Fixed {
                width: FixedWidth::UInt,
                value: n,
            },
            other => other,
        },
        Type::Float => match cv {
            ConstValue::Int(n) => ConstValue::Float(n as f64),
            other => other,
        },
        _ => cv,
    }
}

/// Scope stack of known constants (`let` + pattern binds).
pub(crate) type ConstScopes = Vec<HashMap<PathKey, ConstValue>>;
pub(crate) type ConstScopesRef<'a> = &'a [HashMap<PathKey, ConstValue>];

// ── Path facts ─────────────────────────────────────────────────────────

#[derive(Debug, Clone, PartialEq)]
pub(crate) enum PathFact {
    Int(IntFact),
    Const(ConstValue),
    /// Proven `≠ c` on this path (from `x != c` true or `x == c` false).
    NotEqual(ConstValue),
    Payload(Type),
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum CondConst {
    AlwaysTrue,
    AlwaysFalse,
    Unknown,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum IntFact {
    NonZero,
    Zero,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum DivisorStatus {
    Zero,
    NonZero,
    Unknown,
}

#[derive(Debug, Clone, Default)]
pub(crate) struct CondFacts {
    pub(crate) on_true: HashMap<PathKey, PathFact>,
    pub(crate) on_false: HashMap<PathKey, PathFact>,
}

pub(crate) type TypeLookup<'a> = dyn Fn(&str) -> Option<Type> + 'a;

// ── Const evaluation ───────────────────────────────────────────────────

pub(crate) fn eval_const(
    expr: &Expr,
    facts: &[HashMap<PathKey, PathFact>],
    consts: ConstScopesRef<'_>,
) -> Option<ConstValue> {
    match &expr.kind {
        ExprKind::Bool(b) => Some(ConstValue::Bool(*b)),
        ExprKind::Int(n) => Some(ConstValue::Int(*n)),
        ExprKind::Float(f) if f.is_finite() => Some(ConstValue::Float(*f)),
        ExprKind::Float(_) => None,
        ExprKind::Str(s) => Some(ConstValue::String(s.clone())),
        ExprKind::Void => Some(ConstValue::Void),
        ExprKind::Var(_) | ExprKind::Field { .. } | ExprKind::Index { .. } => {
            let path = expr_path(expr, facts, consts)?;
            known_const_path(&path, facts, consts)
        }
        ExprKind::CtorName(tag) => Some(ConstValue::Ctor {
            tag: tag.clone(),
            args: vec![],
        }),
        ExprKind::Unary {
            op: UnaryOp::Neg,
            operand,
        } => match eval_const(operand, facts, consts)? {
            ConstValue::Int(n) => Some(ConstValue::Int(n.checked_neg()?)),
            ConstValue::Fixed { width, value } => Some(ConstValue::Fixed {
                width,
                value: value.checked_neg()?,
            }),
            ConstValue::Float(f) => Some(ConstValue::Float(-f)),
            _ => None,
        },
        ExprKind::Unary {
            op: UnaryOp::Not,
            operand,
        } => {
            let v = eval_const(operand, facts, consts)?;
            Some(ConstValue::Bool(!v.to_bool()?))
        }
        ExprKind::Binary { op, lhs, rhs } => {
            let l = eval_const(lhs, facts, consts)?;
            let r = eval_const(rhs, facts, consts)?;
            eval_const_binary(*op, &l, &r)
        }
        ExprKind::Call { callee, args } => {
            let ExprKind::CtorName(tag) = &callee.kind else {
                return None;
            };
            let mut carg = Vec::with_capacity(args.len());
            for a in args {
                match a {
                    Arg::Bare(e) | Arg::Labeled { value: e, .. } => {
                        carg.push(eval_const(e, facts, consts)?);
                    }
                    Arg::Spread(_) => return None,
                }
            }
            Some(ConstValue::Ctor {
                tag: tag.clone(),
                args: carg,
            })
        }
        ExprKind::List(elems) => {
            let mut out = Vec::with_capacity(elems.len());
            for e in elems {
                out.push(eval_const(e, facts, consts)?);
            }
            Some(ConstValue::List(out))
        }
        ExprKind::Record(items) => {
            let mut fields = Vec::new();
            for item in items {
                match item {
                    RecordItem::Field { name, value } => {
                        fields.push((name.name.clone(), eval_const(value, facts, consts)?));
                    }
                    RecordItem::Spread(_) => return None,
                }
            }
            Some(ConstValue::Record(fields))
        }
        ExprKind::DictLit(entries) => {
            let mut out = Vec::with_capacity(entries.len());
            for e in entries {
                let k = eval_const(&e.key, facts, consts)?;
                let v = eval_const(&e.value, facts, consts)?;
                out.push((k, v));
            }
            Some(ConstValue::Dict(out))
        }
        _ => None,
    }
}

fn eval_const_binary(op: BinaryOp, l: &ConstValue, r: &ConstValue) -> Option<ConstValue> {
    match op {
        BinaryOp::Eq => Some(ConstValue::Bool(l.eq_const(r))),
        BinaryOp::Ne => Some(ConstValue::Bool(!l.eq_const(r))),
        BinaryOp::Lt | BinaryOp::Le | BinaryOp::Gt | BinaryOp::Ge => {
            let a = l.as_number()?;
            let b = r.as_number()?;
            let holds = match op {
                BinaryOp::Lt => a < b,
                BinaryOp::Le => a <= b,
                BinaryOp::Gt => a > b,
                BinaryOp::Ge => a >= b,
                _ => unreachable!(),
            };
            Some(ConstValue::Bool(holds))
        }
        BinaryOp::Add | BinaryOp::Sub | BinaryOp::Mul | BinaryOp::Div | BinaryOp::Rem => {
            if let (Some(a), Some(b)) = (l.as_integer(), r.as_integer()) {
                let n = match op {
                    BinaryOp::Add => a.checked_add(b)?,
                    BinaryOp::Sub => a.checked_sub(b)?,
                    BinaryOp::Mul => a.checked_mul(b)?,
                    BinaryOp::Div if b != 0 => a.checked_div(b)?,
                    BinaryOp::Rem if b != 0 => a.checked_rem(b)?,
                    _ => return None,
                };
                // Preserve fixed width when both sides share one width.
                match (l, r) {
                    (
                        ConstValue::Fixed { width: w1, .. },
                        ConstValue::Fixed { width: w2, .. },
                    ) if w1 == w2 => Some(ConstValue::Fixed {
                        width: *w1,
                        value: n,
                    }),
                    _ => Some(ConstValue::Int(n)),
                }
            } else {
                let a = l.as_number()?;
                let b = r.as_number()?;
                let f = match op {
                    BinaryOp::Add => a + b,
                    BinaryOp::Sub => a - b,
                    BinaryOp::Mul => a * b,
                    BinaryOp::Div if b != 0.0 => a / b,
                    BinaryOp::Rem if b != 0.0 => a % b,
                    _ => return None,
                };
                if f.is_finite() {
                    Some(ConstValue::Float(f))
                } else {
                    None
                }
            }
        }
        BinaryOp::And => Some(ConstValue::Bool(l.to_bool()? && r.to_bool()?)),
        BinaryOp::Or => Some(ConstValue::Bool(l.to_bool()? || r.to_bool()?)),
        _ => None,
    }
}

pub(crate) fn known_const_path(
    path: &PathKey,
    facts: &[HashMap<PathKey, PathFact>],
    consts: ConstScopesRef<'_>,
) -> Option<ConstValue> {
    for frame in facts.iter().rev() {
        if let Some(PathFact::Const(cv)) = frame.get(path) {
            return Some(cv.clone());
        }
        if let Some(PathFact::Int(IntFact::Zero)) = frame.get(path) {
            return Some(ConstValue::Int(0));
        }
    }
    for frame in consts.iter().rev() {
        if let Some(cv) = frame.get(path) {
            return Some(cv.clone());
        }
    }
    // Project from base const.
    match path {
        PathKey::Var(_) => None,
        PathKey::Field { base, name } => {
            let base_cv = known_const_path(base, facts, consts)?;
            base_cv.project_field(name)
        }
        PathKey::Index { base, index } => match index {
            PathIndex::Dyn(ip) => {
                // Resolve dynamic index to a const key, then project.
                let ic = known_const_path(ip, facts, consts)?;
                let pi = path_index_from_const(&ic)?;
                let base_cv = known_const_path(base, facts, consts)?;
                base_cv.project_index(&pi)
            }
            pi => {
                let base_cv = known_const_path(base, facts, consts)?;
                base_cv.project_index(pi)
            }
        },
    }
}

fn known_not_equal(
    path: &PathKey,
    facts: &[HashMap<PathKey, PathFact>],
) -> Option<ConstValue> {
    for frame in facts.iter().rev() {
        if let Some(PathFact::NotEqual(cv)) = frame.get(path) {
            return Some(cv.clone());
        }
        // Innermost exact Const means NotEqual is superseded.
        if matches!(frame.get(path), Some(PathFact::Const(_))) {
            return None;
        }
    }
    None
}

// ── Condition facts ────────────────────────────────────────────────────

pub(crate) fn facts_from_condition(
    cond: &Expr,
    lookup: &TypeLookup<'_>,
    facts: &[HashMap<PathKey, PathFact>],
    consts: ConstScopesRef<'_>,
) -> CondFacts {
    let mut out = CondFacts::default();
    match &cond.kind {
        ExprKind::Binary { op, lhs, rhs } => match op {
            BinaryOp::Eq => {
                if let Some(path) = path_vs_zero(lhs, rhs, facts, consts) {
                    out.on_true
                        .insert(path.clone(), PathFact::Int(IntFact::Zero));
                    out.on_false
                        .insert(path.clone(), PathFact::Int(IntFact::NonZero));
                    out.on_true
                        .insert(path.clone(), PathFact::Const(ConstValue::Int(0)));
                    out.on_false
                        .insert(path, PathFact::NotEqual(ConstValue::Int(0)));
                } else if let Some((path, payload)) = path_vs_none(lhs, rhs, lookup, facts, consts)
                {
                    out.on_false.insert(path, PathFact::Payload(payload));
                } else if let Some((path, cv)) = path_vs_const(lhs, rhs, facts, consts) {
                    install_eq_const(&mut out, path, cv);
                }
            }
            BinaryOp::Ne => {
                if let Some(path) = path_vs_zero(lhs, rhs, facts, consts) {
                    out.on_true
                        .insert(path.clone(), PathFact::Int(IntFact::NonZero));
                    out.on_true
                        .insert(path.clone(), PathFact::NotEqual(ConstValue::Int(0)));
                    out.on_false
                        .insert(path.clone(), PathFact::Int(IntFact::Zero));
                    out.on_false
                        .insert(path, PathFact::Const(ConstValue::Int(0)));
                } else if let Some((path, payload)) = path_vs_none(lhs, rhs, lookup, facts, consts)
                {
                    out.on_true.insert(path, PathFact::Payload(payload));
                } else if let Some((path, cv)) = path_vs_const(lhs, rhs, facts, consts) {
                    out.on_true
                        .insert(path.clone(), PathFact::NotEqual(cv.clone()));
                    if let Some(IntFact::Zero) = cv.as_int_fact() {
                        out.on_true
                            .insert(path.clone(), PathFact::Int(IntFact::NonZero));
                    }
                    out.on_false.insert(path, PathFact::Const(cv));
                }
            }
            BinaryOp::And => {
                // A && B:
                //   true  → A true ∧ B true (B under A true)
                //   false → (A false) ∨ (A true ∧ B false)  → meet of both paths
                let l = facts_from_condition(lhs, lookup, facts, consts);
                let mut stacked_true = facts.to_vec();
                if !l.on_true.is_empty() {
                    stacked_true.push(l.on_true.clone());
                }
                let r = facts_from_condition(rhs, lookup, &stacked_true, consts);
                merge_facts(&mut out.on_true, l.on_true.clone());
                merge_facts(&mut out.on_true, r.on_true.clone());

                match condition_constness(lhs, facts, consts) {
                    CondConst::AlwaysTrue => {
                        out.on_false = r.on_false;
                    }
                    CondConst::AlwaysFalse => {
                        out.on_false = l.on_false;
                    }
                    CondConst::Unknown => {
                        // Path 1: A false
                        let path1 = l.on_false.clone();
                        // Path 2: A true ∧ B false
                        let mut path2 = l.on_true.clone();
                        merge_facts(&mut path2, r.on_false);
                        out.on_false = meet_facts(path1, path2);
                        // Degenerate: if RHS is always true, false ⇒ A false only
                        if condition_constness(rhs, &stacked_true, consts) == CondConst::AlwaysTrue
                        {
                            out.on_false = l.on_false;
                        }
                    }
                }
            }
            BinaryOp::Or => {
                // A || B:
                //   false → A false ∧ B false (B under A false)
                //   true  → (A true) ∨ (A false ∧ B true)  → meet of both paths
                let l = facts_from_condition(lhs, lookup, facts, consts);
                let mut stacked_false = facts.to_vec();
                if !l.on_false.is_empty() {
                    stacked_false.push(l.on_false.clone());
                }
                let r = facts_from_condition(rhs, lookup, &stacked_false, consts);
                merge_facts(&mut out.on_false, l.on_false.clone());
                merge_facts(&mut out.on_false, r.on_false.clone());

                match condition_constness(lhs, facts, consts) {
                    CondConst::AlwaysFalse => {
                        out.on_true = r.on_true;
                    }
                    CondConst::AlwaysTrue => {
                        out.on_true = l.on_true;
                    }
                    CondConst::Unknown => {
                        let path1 = l.on_true.clone();
                        let mut path2 = l.on_false.clone();
                        merge_facts(&mut path2, r.on_true);
                        out.on_true = meet_facts(path1, path2);
                        if condition_constness(rhs, &stacked_false, consts)
                            == CondConst::AlwaysFalse
                        {
                            out.on_true = l.on_true;
                        }
                    }
                }
            }
            BinaryOp::Lt | BinaryOp::Le | BinaryOp::Gt | BinaryOp::Ge => {
                // No path facts from order; constness handled separately.
            }
            _ => {}
        },
        ExprKind::Unary {
            op: UnaryOp::Not,
            operand,
        } => {
            let inner = facts_from_condition(operand, lookup, facts, consts);
            out.on_true = inner.on_false;
            out.on_false = inner.on_true;
        }
        ExprKind::Var(name) => {
            if let Some(ty) = lookup(name) {
                let path = PathKey::var(name.clone());
                if let Some(payload) = option_payload(&ty) {
                    out.on_true.insert(path, PathFact::Payload(payload));
                } else if matches!(ty, Type::Bool) {
                    out.on_true
                        .insert(path.clone(), PathFact::Const(ConstValue::Bool(true)));
                    out.on_false
                        .insert(path, PathFact::Const(ConstValue::Bool(false)));
                }
            }
        }
        ExprKind::Field { .. } | ExprKind::Index { .. } => {
            if let Some(path) = expr_path(cond, facts, consts) {
                // Option-typed field: if (r.opt) narrows payload on that path.
                if let PathKey::Var(n) = path.root_var() {
                    if let Some(ty) = lookup(&n) {
                        let _ = ty; // type of whole path needs field resolve — best-effort via const
                    }
                }
                // If path has Option const Some/None, bare use is handled in condition_constness.
                // For type-directed Option field, checker may pass refined lookup later.
                if let Some(cv) = known_const_path(&path, facts, consts) {
                    if let ConstValue::Ctor { tag, args } = &cv {
                        if tag == "Some" && args.len() == 1 {
                            // true already Some; false would be None — no payload type without ty
                        }
                    }
                }
            }
        }
        _ => {}
    }
    out
}

/// Option presence on a path when we know the **type** of that path is Option[T].
pub(crate) fn facts_option_presence(path: PathKey, payload: Type) -> CondFacts {
    let mut out = CondFacts::default();
    out.on_true.insert(path, PathFact::Payload(payload));
    out
}

fn install_eq_const(out: &mut CondFacts, path: PathKey, cv: ConstValue) {
    if let Some(f) = cv.as_int_fact() {
        out.on_true.insert(path.clone(), PathFact::Int(f));
        if f == IntFact::Zero {
            out.on_false
                .insert(path.clone(), PathFact::Int(IntFact::NonZero));
        }
    }
    out.on_false
        .insert(path.clone(), PathFact::NotEqual(cv.clone()));
    out.on_true.insert(path, PathFact::Const(cv));
}

impl PathKey {
    fn root_var(&self) -> PathKey {
        match self {
            PathKey::Var(_) => self.clone(),
            PathKey::Field { base, .. } | PathKey::Index { base, .. } => base.root_var(),
        }
    }
}

// ── Condition constness (R-FLOW-DEAD) ──────────────────────────────────

pub(crate) fn condition_constness(
    cond: &Expr,
    facts: &[HashMap<PathKey, PathFact>],
    consts: ConstScopesRef<'_>,
) -> CondConst {
    if let Some(cv) = eval_const(cond, facts, consts) {
        if let Some(b) = cv.to_bool() {
            return if b {
                CondConst::AlwaysTrue
            } else {
                CondConst::AlwaysFalse
            };
        }
    }
    match &cond.kind {
        ExprKind::Unary {
            op: UnaryOp::Not,
            operand,
        } => match condition_constness(operand, facts, consts) {
            CondConst::AlwaysTrue => CondConst::AlwaysFalse,
            CondConst::AlwaysFalse => CondConst::AlwaysTrue,
            CondConst::Unknown => CondConst::Unknown,
        },
        ExprKind::Binary { op, lhs, rhs } => match op {
            BinaryOp::And => {
                let l = condition_constness(lhs, facts, consts);
                let mut stacked = facts.to_vec();
                let lf = facts_from_condition(lhs, &|_| None, facts, consts);
                if !lf.on_true.is_empty() {
                    stacked.push(lf.on_true);
                }
                let r = condition_constness(rhs, &stacked, consts);
                match (l, r) {
                    (CondConst::AlwaysFalse, _) | (_, CondConst::AlwaysFalse) => {
                        CondConst::AlwaysFalse
                    }
                    (CondConst::AlwaysTrue, CondConst::AlwaysTrue) => CondConst::AlwaysTrue,
                    _ => CondConst::Unknown,
                }
            }
            BinaryOp::Or => {
                let l = condition_constness(lhs, facts, consts);
                let mut stacked = facts.to_vec();
                let lf = facts_from_condition(lhs, &|_| None, facts, consts);
                if !lf.on_false.is_empty() {
                    stacked.push(lf.on_false);
                }
                let r = condition_constness(rhs, &stacked, consts);
                match (l, r) {
                    (CondConst::AlwaysTrue, _) | (_, CondConst::AlwaysTrue) => {
                        CondConst::AlwaysTrue
                    }
                    (CondConst::AlwaysFalse, CondConst::AlwaysFalse) => CondConst::AlwaysFalse,
                    _ => CondConst::Unknown,
                }
            }
            BinaryOp::Eq | BinaryOp::Ne => {
                let eq = matches!(op, BinaryOp::Eq);
                if let (Some(a), Some(b)) = (
                    eval_const(lhs, facts, consts),
                    eval_const(rhs, facts, consts),
                ) {
                    let holds = a.eq_const(&b);
                    return if eq == holds {
                        CondConst::AlwaysTrue
                    } else {
                        CondConst::AlwaysFalse
                    };
                }
                // path != c when path has NotEqual(c) and we're testing == c
                if let Some((path, cv)) = path_vs_const(lhs, rhs, facts, consts) {
                    if let Some(ne) = known_not_equal(&path, facts) {
                        if ne.eq_const(&cv) {
                            return if eq {
                                CondConst::AlwaysFalse
                            } else {
                                CondConst::AlwaysTrue
                            };
                        }
                    }
                    if let Some(known) = known_const_path(&path, facts, consts) {
                        let holds = known.eq_const(&cv);
                        return if eq == holds {
                            CondConst::AlwaysTrue
                        } else {
                            CondConst::AlwaysFalse
                        };
                    }
                }
                if let Some(path) = path_vs_zero(lhs, rhs, facts, consts) {
                    return match known_int_fact(&path, facts, consts) {
                        Some(IntFact::Zero) => {
                            if eq {
                                CondConst::AlwaysTrue
                            } else {
                                CondConst::AlwaysFalse
                            }
                        }
                        Some(IntFact::NonZero) => {
                            if eq {
                                CondConst::AlwaysFalse
                            } else {
                                CondConst::AlwaysTrue
                            }
                        }
                        None => CondConst::Unknown,
                    };
                }
                CondConst::Unknown
            }
            BinaryOp::Lt | BinaryOp::Le | BinaryOp::Gt | BinaryOp::Ge => {
                if let (Some(a), Some(b)) = (
                    eval_const(lhs, facts, consts),
                    eval_const(rhs, facts, consts),
                ) {
                    if let Some(ConstValue::Bool(holds)) = eval_const_binary(*op, &a, &b) {
                        return if holds {
                            CondConst::AlwaysTrue
                        } else {
                            CondConst::AlwaysFalse
                        };
                    }
                }
                CondConst::Unknown
            }
            _ => CondConst::Unknown,
        },
        ExprKind::Var(_) | ExprKind::Field { .. } | ExprKind::Index { .. } => {
            if let Some(path) = expr_path(cond, facts, consts) {
                match known_const_path(&path, facts, consts).and_then(|c| c.to_bool()) {
                    Some(true) => CondConst::AlwaysTrue,
                    Some(false) => CondConst::AlwaysFalse,
                    None => CondConst::Unknown,
                }
            } else {
                CondConst::Unknown
            }
        }
        ExprKind::Bool(true) => CondConst::AlwaysTrue,
        ExprKind::Bool(false) => CondConst::AlwaysFalse,
        _ => CondConst::Unknown,
    }
}

fn known_int_fact(
    path: &PathKey,
    facts: &[HashMap<PathKey, PathFact>],
    consts: ConstScopesRef<'_>,
) -> Option<IntFact> {
    for frame in facts.iter().rev() {
        if let Some(PathFact::Int(f)) = frame.get(path) {
            return Some(*f);
        }
        if let Some(PathFact::Const(cv)) = frame.get(path) {
            if let Some(f) = cv.as_int_fact() {
                return Some(f);
            }
        }
    }
    known_const_path(path, &[], consts).and_then(|c| c.as_int_fact())
}

fn path_vs_const(
    lhs: &Expr,
    rhs: &Expr,
    facts: &[HashMap<PathKey, PathFact>],
    consts: ConstScopesRef<'_>,
) -> Option<(PathKey, ConstValue)> {
    if let Some(path) = expr_path(lhs, facts, consts) {
        if let Some(cv) = eval_const(rhs, facts, consts) {
            // Prefer const RHS that is not itself the same path only.
            return Some((path, cv));
        }
    }
    if let Some(path) = expr_path(rhs, facts, consts) {
        if let Some(cv) = eval_const(lhs, facts, consts) {
            return Some((path, cv));
        }
    }
    None
}

fn path_vs_zero(
    lhs: &Expr,
    rhs: &Expr,
    facts: &[HashMap<PathKey, PathFact>],
    consts: ConstScopesRef<'_>,
) -> Option<PathKey> {
    if is_zero_literal(rhs) {
        return expr_path(lhs, facts, consts);
    }
    if is_zero_literal(lhs) {
        return expr_path(rhs, facts, consts);
    }
    None
}

fn path_vs_none(
    lhs: &Expr,
    rhs: &Expr,
    lookup: &TypeLookup<'_>,
    facts: &[HashMap<PathKey, PathFact>],
    consts: ConstScopesRef<'_>,
) -> Option<(PathKey, Type)> {
    let try_side = |path_expr: &Expr, none_side: &Expr| -> Option<(PathKey, Type)> {
        if !is_none_ctor(none_side) {
            return None;
        }
        let path = expr_path(path_expr, facts, consts)?;
        // Type only for simple vars today; field Option uses env on root only when Var.
        if let PathKey::Var(n) = &path {
            if let Some(ty) = lookup(n) {
                if let Some(payload) = option_payload(&ty) {
                    return Some((path, payload));
                }
            }
        }
        None
    };
    try_side(lhs, rhs).or_else(|| try_side(rhs, lhs))
}

pub(crate) fn merge_facts(dst: &mut HashMap<PathKey, PathFact>, src: HashMap<PathKey, PathFact>) {
    for (k, v) in src {
        dst.insert(k, v);
    }
}

/// Facts that hold on **both** alternative paths (meet / intersection).
///
/// Used for the false side of `A && B` and the true side of `A || B`, where
/// control can arrive via either disjunct. Also used for residual facts after
/// a statement-`if` when control can fall through from either arm.
pub(crate) fn meet_facts(
    a: HashMap<PathKey, PathFact>,
    b: HashMap<PathKey, PathFact>,
) -> HashMap<PathKey, PathFact> {
    let mut out = HashMap::new();
    for (k, va) in a {
        if let Some(vb) = b.get(&k) {
            if let Some(m) = meet_path_fact(&va, vb) {
                out.insert(k, m);
            }
        }
    }
    out
}

/// Path facts that hold after a statement-`if` when control falls through.
///
/// - Then always exits, else may fall through → false-path facts (+ else residual).
/// - Else always exits, then may fall through → true-path facts (+ then residual).
/// - Both can fall through → meet of the two paths.
/// - Both always exit → empty (no fall-through).
///
/// Incomplete early-exit `if (c) { return … }` is the first case with empty
/// else residual: residual is just `on_false`.
pub(crate) fn residual_after_stmt_if(
    then_exits: bool,
    else_exits: bool,
    on_true: HashMap<PathKey, PathFact>,
    on_false: HashMap<PathKey, PathFact>,
    then_residual: HashMap<PathKey, PathFact>,
    else_residual: HashMap<PathKey, PathFact>,
) -> HashMap<PathKey, PathFact> {
    let then_path = {
        let mut m = on_true;
        merge_facts(&mut m, then_residual);
        m
    };
    let else_path = {
        let mut m = on_false;
        merge_facts(&mut m, else_residual);
        m
    };
    match (then_exits, else_exits) {
        (true, true) => HashMap::new(),
        (true, false) => else_path,
        (false, true) => then_path,
        (false, false) => meet_facts(then_path, else_path),
    }
}

fn meet_path_fact(a: &PathFact, b: &PathFact) -> Option<PathFact> {
    match (a, b) {
        (PathFact::Const(x), PathFact::Const(y)) if x.eq_const(y) => {
            Some(PathFact::Const(x.clone()))
        }
        (PathFact::Int(x), PathFact::Int(y)) if x == y => Some(PathFact::Int(*x)),
        (PathFact::NotEqual(x), PathFact::NotEqual(y)) if x.eq_const(y) => {
            Some(PathFact::NotEqual(x.clone()))
        }
        (PathFact::Payload(x), PathFact::Payload(y)) if type_shape_eq(x, y) => {
            Some(PathFact::Payload(x.clone()))
        }
        // Const implies Int fact when magnitudes agree.
        (PathFact::Const(c), PathFact::Int(f)) | (PathFact::Int(f), PathFact::Const(c)) => {
            match (c.as_int_fact(), f) {
                (Some(cf), f) if cf == *f => Some(PathFact::Int(*f)),
                _ => None,
            }
        }
        _ => None,
    }
}

fn is_none_ctor(expr: &Expr) -> bool {
    matches!(&expr.kind, ExprKind::CtorName(n) if n == "None")
}

pub(crate) fn is_zero_literal(expr: &Expr) -> bool {
    match &expr.kind {
        ExprKind::Int(0) => true,
        ExprKind::Float(f) => *f == 0.0,
        ExprKind::Unary {
            op: UnaryOp::Neg,
            operand,
        } => match &operand.kind {
            ExprKind::Int(0) => true,
            ExprKind::Float(f) => *f == 0.0,
            _ => false,
        },
        _ => false,
    }
}

pub(crate) fn is_nonzero_numeric_literal(expr: &Expr) -> bool {
    match &expr.kind {
        ExprKind::Int(n) => *n != 0,
        ExprKind::Float(f) => *f != 0.0,
        ExprKind::Unary {
            op: UnaryOp::Neg,
            operand,
        } => match &operand.kind {
            ExprKind::Int(n) => *n != 0,
            ExprKind::Float(f) => *f != 0.0,
            _ => false,
        },
        _ => false,
    }
}

pub(crate) fn divisor_status(
    expr: &Expr,
    facts: &[HashMap<PathKey, PathFact>],
    consts: ConstScopesRef<'_>,
) -> DivisorStatus {
    if is_zero_literal(expr) {
        return DivisorStatus::Zero;
    }
    if is_nonzero_numeric_literal(expr) {
        return DivisorStatus::NonZero;
    }
    if let Some(cv) = eval_const(expr, facts, consts) {
        match cv.as_int_fact() {
            Some(IntFact::Zero) => return DivisorStatus::Zero,
            Some(IntFact::NonZero) => return DivisorStatus::NonZero,
            None => {}
        }
    }
    if let Some(path) = expr_path(expr, facts, consts) {
        if let Some(f) = known_int_fact(&path, facts, consts) {
            return match f {
                IntFact::Zero => DivisorStatus::Zero,
                IntFact::NonZero => DivisorStatus::NonZero,
            };
        }
    }
    DivisorStatus::Unknown
}

pub(crate) fn option_payload(ty: &Type) -> Option<Type> {
    match ty {
        Type::Named { name, args, .. } if name == "Option" && args.len() == 1 => {
            Some(args[0].clone())
        }
        _ => None,
    }
}

/// Payload type for **presence** narrowing when `toBool` is true.
///
/// - `Option[T]` → `T` (prelude)
/// - User ADT with **exactly two** constructors: one nullary + one single
///   payload `P` → `P` (custom `toBool` presence types)
///
/// Shape ctors and multi-payload ADTs are not auto-narrowed.
pub(crate) fn presence_payload(ty: &Type, adts: &AdtTable) -> Option<Type> {
    if let Some(p) = option_payload(ty) {
        return Some(p);
    }
    let Type::Named {
        name,
        module,
        args,
    } = ty
    else {
        return None;
    };
    // Result is multi-payload both ways — not a presence type.
    if name == "Result" || name == "AsyncResult" {
        return None;
    }
    let adt = adts.get(&(module.clone(), name.clone()))?;
    if adt.ctors.len() != 2 {
        return None;
    }
    let mut saw_nullary = false;
    let mut payload: Option<Type> = None;
    for c in &adt.ctors {
        match &c.kind {
            CtorShape::Nullary => {
                if saw_nullary {
                    return None;
                }
                saw_nullary = true;
            }
            CtorShape::Payload(p) => {
                if payload.is_some() {
                    return None;
                }
                let mut map = HashMap::new();
                for (param, arg) in adt.params.iter().zip(args.iter()) {
                    map.insert(param.clone(), arg.clone());
                }
                payload = Some(substitute_params(p, &map));
            }
            CtorShape::Shape(_) => return None,
        }
    }
    if saw_nullary {
        payload
    } else {
        None
    }
}

/// Facts for bare-path presence (`if (x)` when `x` has a presence payload).
pub(crate) fn facts_presence(path: PathKey, payload: Type) -> CondFacts {
    facts_option_presence(path, payload)
}

pub(crate) fn payload_from_pattern(
    pat: &Pattern,
    scrut_ty: &Type,
    adts: &AdtTable,
) -> Option<Type> {
    match &pat.kind {
        PatternKind::Ctor(cp) => ctor_payload_ty(&cp.ctor.name, scrut_ty, adts),
        PatternKind::As { inner, .. } => payload_from_pattern(inner, scrut_ty, adts),
        PatternKind::Or(alts) => {
            let mut refined: Option<Type> = None;
            for alt in alts {
                let p = payload_from_pattern(alt, scrut_ty, adts)?;
                match &refined {
                    None => refined = Some(p),
                    Some(prev) if type_shape_eq(prev, &p) => {}
                    Some(_) => return None,
                }
            }
            refined
        }
        _ => None,
    }
}

pub(crate) fn ctor_payload_ty(ctor_name: &str, scrut_ty: &Type, adts: &AdtTable) -> Option<Type> {
    match scrut_ty {
        Type::Named { name, args, .. }
            if name == "Option" && ctor_name == "Some" && args.len() == 1 =>
        {
            Some(args[0].clone())
        }
        Type::Named { name, args, .. }
            if name == "Result" && ctor_name == "Ok" && args.len() == 2 =>
        {
            Some(args[0].clone())
        }
        Type::Named { name, args, .. }
            if name == "Result" && ctor_name == "Err" && args.len() == 2 =>
        {
            Some(args[1].clone())
        }
        Type::Named {
            name,
            module,
            args,
        } => {
            let adt = adts.get(&(module.clone(), name.clone()))?;
            let ctor = adt.ctors.iter().find(|c| c.name == ctor_name)?;
            match &ctor.kind {
                CtorShape::Payload(p) => {
                    let mut map = HashMap::new();
                    for (param, arg) in adt.params.iter().zip(args.iter()) {
                        map.insert(param.clone(), arg.clone());
                    }
                    Some(substitute_params(p, &map))
                }
                CtorShape::Nullary | CtorShape::Shape(_) => None,
            }
        }
        _ => None,
    }
}

pub(crate) fn refined_payload(
    path: &PathKey,
    facts: &[HashMap<PathKey, PathFact>],
) -> Option<Type> {
    for frame in facts.iter().rev() {
        if let Some(PathFact::Payload(ty)) = frame.get(path) {
            return Some(ty.clone());
        }
    }
    None
}

// ── Match: const scrutinee + pattern binds ─────────────────────────────

/// Whether `pat` can match constant `cv`. `None` = unknown.
pub(crate) fn pattern_matches_const(pat: &Pattern, cv: &ConstValue) -> Option<bool> {
    match &pat.kind {
        PatternKind::Wildcard | PatternKind::Binding(_) => Some(true),
        PatternKind::Literal(lit) => match (lit, cv) {
            (PatternLit::Int(n), other) => Some(other.as_integer() == Some(*n)),
            (PatternLit::Str(s), ConstValue::String(t)) => Some(s == t),
            (PatternLit::Bool(b), ConstValue::Bool(c)) => Some(b == c),
            (PatternLit::Void, ConstValue::Void) => Some(true),
            _ => Some(false),
        },
        PatternKind::Ctor(cp) => match cv {
            ConstValue::Ctor { tag, args } if tag == &cp.ctor.name => {
                if cp.args.is_empty() {
                    return Some(args.is_empty());
                }
                // Single bare/payload arg.
                if cp.args.len() == 1 && args.len() == 1 {
                    use crate::ast::CtorPatternArg;
                    match &cp.args[0] {
                        CtorPatternArg::Bare(p) | CtorPatternArg::Named { pattern: p, .. } => {
                            return pattern_matches_const(p, &args[0]);
                        }
                    }
                }
                Some(true) // shape: unknown field-level without more info
            }
            ConstValue::Ctor { .. } => Some(false),
            _ => None,
        },
        PatternKind::As { inner, .. } => pattern_matches_const(inner, cv),
        PatternKind::Or(alts) => {
            let mut any_true = false;
            let mut all_false = true;
            for a in alts {
                match pattern_matches_const(a, cv) {
                    Some(true) => any_true = true,
                    Some(false) => {}
                    None => all_false = false,
                }
            }
            if any_true {
                Some(true)
            } else if all_false && !alts.is_empty() {
                // only if every alt returned Some(false)
                let all_no = alts
                    .iter()
                    .all(|a| pattern_matches_const(a, cv) == Some(false));
                if all_no {
                    Some(false)
                } else {
                    None
                }
            } else {
                None
            }
        }
        PatternKind::List(lp) => match cv {
            ConstValue::List(xs) => {
                if lp.rest.is_none() && lp.elements.len() != xs.len() {
                    return Some(false);
                }
                if lp.rest.is_none() {
                    for (p, x) in lp.elements.iter().zip(xs.iter()) {
                        match pattern_matches_const(p, x) {
                            Some(true) => {}
                            Some(false) => return Some(false),
                            None => return None,
                        }
                    }
                    Some(true)
                } else {
                    None
                }
            }
            _ => Some(false),
        },
        PatternKind::Record(rp) => match cv {
            ConstValue::Record(fs) => {
                for f in &rp.fields {
                    match f {
                        RecordFieldPattern::Pun(n) => {
                            if !fs.iter().any(|(m, _)| m == &n.name) {
                                return Some(false);
                            }
                        }
                        RecordFieldPattern::Named { name, pattern } => {
                            let Some((_, v)) = fs.iter().find(|(m, _)| m == &name.name) else {
                                return Some(false);
                            };
                            match pattern_matches_const(pattern, v) {
                                Some(true) => {}
                                Some(false) => return Some(false),
                                None => return None,
                            }
                        }
                    }
                }
                Some(true)
            }
            _ => Some(false),
        },
    }
}

/// Bindings introduced by `pat` when matching constant `cv` → name → const.
pub(crate) fn pattern_const_binds(
    pat: &Pattern,
    cv: &ConstValue,
) -> HashMap<String, ConstValue> {
    let mut out = HashMap::new();
    collect_pattern_const_binds(pat, cv, &mut out);
    out
}

fn collect_pattern_const_binds(
    pat: &Pattern,
    cv: &ConstValue,
    out: &mut HashMap<String, ConstValue>,
) {
    match &pat.kind {
        PatternKind::Binding(name) => {
            if name != "_" {
                out.insert(name.clone(), cv.clone());
            }
        }
        PatternKind::As { inner, name } => {
            collect_pattern_const_binds(inner, cv, out);
            if name.name != "_" {
                out.insert(name.name.clone(), cv.clone());
            }
        }
        PatternKind::Ctor(cp) => {
            if let ConstValue::Ctor { tag, args } = cv {
                if tag == &cp.ctor.name && cp.args.len() == 1 && args.len() == 1 {
                    use crate::ast::CtorPatternArg;
                    match &cp.args[0] {
                        CtorPatternArg::Bare(p) | CtorPatternArg::Named { pattern: p, .. } => {
                            collect_pattern_const_binds(p, &args[0], out);
                        }
                    }
                }
            }
        }
        PatternKind::Literal(_) | PatternKind::Wildcard => {}
        PatternKind::Or(alts) => {
            // Only bind if all alts bind the same names to equal consts.
            if alts.is_empty() {
                return;
            }
            let first = pattern_const_binds(&alts[0], cv);
            let mut ok = true;
            for a in &alts[1..] {
                let m = pattern_const_binds(a, cv);
                if m != first {
                    ok = false;
                    break;
                }
            }
            if ok {
                out.extend(first);
            }
        }
        PatternKind::List(lp) => {
            if let ConstValue::List(xs) = cv {
                for (p, x) in lp.elements.iter().zip(xs.iter()) {
                    collect_pattern_const_binds(p, x, out);
                }
            }
        }
        PatternKind::Record(rp) => {
            if let ConstValue::Record(fs) = cv {
                for f in &rp.fields {
                    match f {
                        RecordFieldPattern::Pun(n) => {
                            if let Some((_, v)) = fs.iter().find(|(m, _)| m == &n.name) {
                                if n.name != "_" {
                                    out.insert(n.name.clone(), v.clone());
                                }
                            }
                        }
                        RecordFieldPattern::Named { name, pattern } => {
                            if let Some((_, v)) = fs.iter().find(|(m, _)| m == &name.name) {
                                collect_pattern_const_binds(pattern, v, out);
                            }
                        }
                    }
                }
            }
        }
    }
}

/// Whether `scrut_ty` is Option or Result (smart-cast payload on match arms).
/// User ADTs keep their ADT type on the scrutinee; use pattern binds for payloads.
fn is_option_or_result(ty: &Type) -> bool {
    matches!(
        ty,
        Type::Named { name, .. } if name == "Option" || name == "Result"
    )
}

/// Facts about a scrutinee path from a match pattern (payload + optional const).
pub(crate) fn facts_from_match_pattern(
    path: &PathKey,
    pat: &Pattern,
    scrut_ty: &Type,
    adts: &AdtTable,
    scrut_const: Option<&ConstValue>,
) -> HashMap<PathKey, PathFact> {
    let mut facts = HashMap::new();
    // Payload smart-cast of the scrutinee only for Option/Result. User ADTs
    // (e.g. PathOpaque) must keep the ADT type when the binding is reused as
    // the outer type (`path: baseUrl.path`).
    if is_option_or_result(scrut_ty) {
        if let Some(payload) = payload_from_pattern(pat, scrut_ty, adts) {
            facts.insert(path.clone(), PathFact::Payload(payload));
        }
    }
    if let Some(cv) = scrut_const {
        if pattern_matches_const(pat, cv) == Some(true) {
            // Keep exact scrutinee const on this arm.
            facts.insert(path.clone(), PathFact::Const(cv.clone()));
        }
    } else if let PatternKind::Literal(lit) = &pat.kind {
        let cv = match lit {
            PatternLit::Int(n) => Some(ConstValue::Int(*n)),
            PatternLit::Str(s) => Some(ConstValue::String(s.clone())),
            PatternLit::Bool(b) => Some(ConstValue::Bool(*b)),
            PatternLit::Void => Some(ConstValue::Void),
        };
        if let Some(cv) = cv {
            facts.insert(path.clone(), PathFact::Const(cv));
        }
    } else if let PatternKind::Ctor(cp) = &pat.kind {
        if cp.args.is_empty() {
            facts.insert(
                path.clone(),
                PathFact::Const(ConstValue::Ctor {
                    tag: cp.ctor.name.clone(),
                    args: vec![],
                }),
            );
        }
    }
    facts
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::ast::{BinaryOp, Expr, ExprKind};
    use crate::diag::{FileId, Span};

    fn sp() -> Span {
        Span {
            file: FileId(0),
            start: 0,
            end: 1,
        }
    }

    fn var(name: &str) -> Expr {
        Expr {
            span: sp(),
            kind: ExprKind::Var(name.into()),
        }
    }

    fn field(base: Expr, name: &str) -> Expr {
        Expr {
            span: sp(),
            kind: ExprKind::Field {
                base: Box::new(base),
                name: crate::ast::LowerName {
                    name: name.into(),
                    span: sp(),
                },
            },
        }
    }

    fn int(n: i64) -> Expr {
        Expr {
            span: sp(),
            kind: ExprKind::Int(n),
        }
    }

    fn bin(op: BinaryOp, lhs: Expr, rhs: Expr) -> Expr {
        Expr {
            span: sp(),
            kind: ExprKind::Binary {
                op,
                lhs: Box::new(lhs),
                rhs: Box::new(rhs),
            },
        }
    }

    #[test]
    fn field_path_const() {
        let mut frame = HashMap::new();
        frame.insert(
            PathKey::var("r"),
            ConstValue::Record(vec![("x".into(), ConstValue::Int(5))]),
        );
        let scopes = vec![frame];
        let e = field(var("r"), "x");
        assert_eq!(
            eval_const(&e, &[], &scopes),
            Some(ConstValue::Int(5))
        );
        let c = bin(BinaryOp::Eq, field(var("r"), "x"), int(5));
        assert_eq!(
            condition_constness(&c, &[], &scopes),
            CondConst::AlwaysTrue
        );
    }

    #[test]
    fn arith_fold() {
        let e = bin(BinaryOp::Add, int(2), int(3));
        assert_eq!(eval_const(&e, &[], &[]), Some(ConstValue::Int(5)));
    }

    #[test]
    fn relational_const() {
        let c = bin(BinaryOp::Lt, int(3), int(5));
        assert_eq!(
            condition_constness(&c, &[], &[]),
            CondConst::AlwaysTrue
        );
    }

    #[test]
    fn not_equal_blocks_eq() {
        let mut frame = HashMap::new();
        frame.insert(
            PathKey::var("a"),
            PathFact::NotEqual(ConstValue::Int(5)),
        );
        let c = bin(BinaryOp::Eq, var("a"), int(5));
        assert_eq!(
            condition_constness(&c, &[frame], &[]),
            CondConst::AlwaysFalse
        );
    }

    #[test]
    fn pattern_some_five() {
        let cv = ConstValue::Ctor {
            tag: "Some".into(),
            args: vec![ConstValue::Int(5)],
        };
        // Binding only
        let pat = Pattern {
            span: sp(),
            kind: PatternKind::Binding("x".into()),
        };
        let binds = pattern_const_binds(&pat, &cv);
        assert_eq!(binds.get("x"), Some(&cv));
    }
}
