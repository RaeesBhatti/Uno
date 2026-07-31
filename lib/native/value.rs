//! Ono native value model (Rust). Immutable values, arena-free Rc sharing.

use std::cell::RefCell;
use std::fmt;
use std::panic::{self, AssertUnwindSafe};
use std::rc::Rc;

/// Runtime value. Clones are cheap (`Rc` for heap payloads).
#[derive(Clone)]
pub enum OnoVal {
    Bool(bool),
    Int(i64),
    Float(f64),
    Null,
    Str(Rc<str>),
    Bytes(Rc<[u8]>),
    List(Rc<[OnoVal]>),
    Adt {
        tag: Rc<str>,
        fields: Rc<[(Rc<str>, OnoVal)]>,
    },
    Record(Rc<[(Rc<str>, OnoVal)]>),
    Fn(OnoFn),
}

pub type OnoNativeFn = Rc<dyn Fn(&[OnoVal]) -> OnoVal>;

#[derive(Clone)]
pub struct OnoFn {
    pub arity: i32,
    pub f: OnoNativeFn,
}

impl fmt::Debug for OnoVal {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{}", inspect(self))
    }
}

// ── constructors ───────────────────────────────────────────────────────

pub fn v_bool(b: bool) -> OnoVal {
    OnoVal::Bool(b)
}
pub fn v_int(i: i64) -> OnoVal {
    OnoVal::Int(i)
}
pub fn v_float(x: f64) -> OnoVal {
    OnoVal::Float(x)
}
pub fn v_null() -> OnoVal {
    OnoVal::Null
}
pub fn v_string(s: &str) -> OnoVal {
    OnoVal::Str(Rc::from(s))
}
pub fn v_bytes(b: &[u8]) -> OnoVal {
    OnoVal::Bytes(Rc::from(b))
}
pub fn v_list(items: Vec<OnoVal>) -> OnoVal {
    OnoVal::List(Rc::from(items.into_boxed_slice()))
}
pub fn v_list_empty() -> OnoVal {
    v_list(vec![])
}
pub fn v_list_prepend(item: OnoVal, onto: OnoVal) -> OnoVal {
    let mut out = vec![item];
    match &onto {
        OnoVal::List(xs) => out.extend(xs.iter().cloned()),
        _ => panic_msg("list_prepend: expected list"),
    }
    v_list(out)
}
pub fn v_nullary(tag: &str) -> OnoVal {
    OnoVal::Adt {
        tag: Rc::from(tag),
        fields: Rc::from([]),
    }
}
pub fn v_payload(tag: &str, value: OnoVal) -> OnoVal {
    OnoVal::Adt {
        tag: Rc::from(tag),
        fields: Rc::from([(Rc::from("value"), value)]),
    }
}
pub fn v_shape(tag: &str, keys: &[&str], fields: &[OnoVal]) -> OnoVal {
    assert_eq!(keys.len(), fields.len());
    let pairs: Vec<(Rc<str>, OnoVal)> = keys
        .iter()
        .zip(fields.iter())
        .map(|(k, v)| (Rc::from(*k), v.clone()))
        .collect();
    OnoVal::Adt {
        tag: Rc::from(tag),
        fields: Rc::from(pairs.into_boxed_slice()),
    }
}
pub fn v_record(keys: &[&str], fields: &[OnoVal]) -> OnoVal {
    assert_eq!(keys.len(), fields.len());
    let pairs: Vec<(Rc<str>, OnoVal)> = keys
        .iter()
        .zip(fields.iter())
        .map(|(k, v)| (Rc::from(*k), v.clone()))
        .collect();
    OnoVal::Record(Rc::from(pairs.into_boxed_slice()))
}
pub fn v_fn_arity(arity: i32, f: impl Fn(&[OnoVal]) -> OnoVal + 'static) -> OnoVal {
    v_fn(arity, f)
}
pub fn v_fn(arity: i32, f: impl Fn(&[OnoVal]) -> OnoVal + 'static) -> OnoVal {
    OnoVal::Fn(OnoFn {
        arity,
        f: Rc::new(f),
    })
}

pub fn v_some(v: OnoVal) -> OnoVal {
    v_payload("Some", v)
}
pub fn v_none() -> OnoVal {
    v_nullary("None")
}
pub fn v_ok(v: OnoVal) -> OnoVal {
    v_payload("Ok", v)
}
pub fn v_err(e: OnoVal) -> OnoVal {
    v_payload("Err", e)
}
pub fn v_overflow() -> OnoVal {
    v_nullary("Overflow")
}
pub fn v_div_by_zero() -> OnoVal {
    v_nullary("DivisionByZero")
}
pub fn v_less() -> OnoVal {
    v_nullary("Less")
}
pub fn v_equal() -> OnoVal {
    v_nullary("Equal")
}
pub fn v_greater() -> OnoVal {
    v_nullary("Greater")
}
pub fn v_keep() -> OnoVal {
    v_nullary("Keep")
}
pub fn v_drop() -> OnoVal {
    v_nullary("Drop")
}
pub fn v_logged() -> OnoVal {
    v_nullary("Logged")
}
pub fn v_printed() -> OnoVal {
    v_nullary("Printed")
}
pub fn v_written() -> OnoVal {
    v_nullary("Written")
}
pub fn v_out_of_range() -> OnoVal {
    v_nullary("OutOfRange")
}
pub fn v_invalid_int() -> OnoVal {
    v_nullary("InvalidInt")
}
pub fn v_decode_error(path: &str, message: &str) -> OnoVal {
    v_shape(
        "DecodeError",
        &["path", "message"],
        &[v_string(path), v_string(message)],
    )
}
pub fn v_io_error(message: &str) -> OnoVal {
    v_shape("IoError", &["message"], &[v_string(message)])
}

// ── predicates / access ────────────────────────────────────────────────

pub fn is_bool(v: &OnoVal) -> bool {
    matches!(v, OnoVal::Bool(_))
}
pub fn is_int(v: &OnoVal) -> bool {
    matches!(v, OnoVal::Int(_))
}
pub fn is_float(v: &OnoVal) -> bool {
    matches!(v, OnoVal::Float(_))
}
pub fn is_string(v: &OnoVal) -> bool {
    matches!(v, OnoVal::Str(_))
}
pub fn is_list(v: &OnoVal) -> bool {
    matches!(v, OnoVal::List(_))
}
pub fn is_adt(v: &OnoVal) -> bool {
    matches!(v, OnoVal::Adt { .. })
}
pub fn is_record(v: &OnoVal) -> bool {
    matches!(v, OnoVal::Record(_))
}
pub fn is_fn(v: &OnoVal) -> bool {
    matches!(v, OnoVal::Fn(_))
}
pub fn is_null(v: &OnoVal) -> bool {
    matches!(v, OnoVal::Null)
}
pub fn is_bytes(v: &OnoVal) -> bool {
    matches!(v, OnoVal::Bytes(_))
}

pub fn as_bool(v: &OnoVal) -> bool {
    match v {
        OnoVal::Bool(b) => *b,
        _ => panic_msg("expected Bool"),
    }
}
pub fn as_int(v: &OnoVal) -> i64 {
    match v {
        OnoVal::Int(i) => *i,
        _ => panic_msg("expected Int"),
    }
}
pub fn as_float(v: &OnoVal) -> f64 {
    match v {
        OnoVal::Float(f) => *f,
        OnoVal::Int(i) => *i as f64,
        _ => panic_msg("expected Float"),
    }
}
pub fn as_str(v: &OnoVal) -> &str {
    match v {
        OnoVal::Str(s) => s,
        _ => panic_msg("expected String"),
    }
}

pub fn truthy(v: &OnoVal) -> bool {
    as_bool(v)
}

pub fn is_ctor(v: &OnoVal, tag: &str) -> bool {
    match v {
        OnoVal::Adt { tag: t, .. } => t.as_ref() == tag,
        _ => false,
    }
}
pub fn is_some(v: &OnoVal) -> bool {
    is_ctor(v, "Some")
}
pub fn is_none(v: &OnoVal) -> bool {
    is_ctor(v, "None")
}
pub fn is_ok(v: &OnoVal) -> bool {
    is_ctor(v, "Ok")
}
pub fn is_err(v: &OnoVal) -> bool {
    is_ctor(v, "Err")
}

pub fn has_field(v: &OnoVal, key: &str) -> bool {
    match v {
        OnoVal::Adt { fields, .. } => fields.iter().any(|(k, _)| k.as_ref() == key),
        OnoVal::Record(fields) => fields.iter().any(|(k, _)| k.as_ref() == key),
        _ => false,
    }
}

pub fn field(v: &OnoVal, key: &str) -> OnoVal {
    match v {
        OnoVal::Adt { fields, .. } | OnoVal::Record(fields) => fields
            .iter()
            .find(|(k, _)| k.as_ref() == key)
            .map(|(_, val)| val.clone())
            .unwrap_or_else(|| panic_msg("missing field")),
        _ => panic_msg("field access on non-record"),
    }
}

pub fn payload_value(v: &OnoVal) -> OnoVal {
    if has_field(v, "value") {
        field(v, "value")
    } else {
        v.clone()
    }
}

pub fn list_len(v: &OnoVal) -> usize {
    match v {
        OnoVal::List(xs) => xs.len(),
        _ => panic_msg("expected List"),
    }
}
pub fn list_get(v: &OnoVal, i: usize) -> OnoVal {
    match v {
        OnoVal::List(xs) => xs
            .get(i)
            .cloned()
            .unwrap_or_else(|| panic_msg("list index out of range")),
        _ => panic_msg("expected List"),
    }
}
pub fn list_slice(v: &OnoVal, from: usize) -> OnoVal {
    match v {
        OnoVal::List(xs) => {
            let from = from.min(xs.len());
            v_list(xs[from..].to_vec())
        }
        _ => panic_msg("expected List"),
    }
}

pub fn eq(a: &OnoVal, b: &OnoVal) -> bool {
    match (a, b) {
        (OnoVal::Bool(x), OnoVal::Bool(y)) => x == y,
        (OnoVal::Int(x), OnoVal::Int(y)) => x == y,
        (OnoVal::Float(x), OnoVal::Float(y)) => x == y,
        (OnoVal::Null, OnoVal::Null) => true,
        (OnoVal::Str(x), OnoVal::Str(y)) => x == y,
        (OnoVal::Bytes(x), OnoVal::Bytes(y)) => x == y,
        (OnoVal::List(x), OnoVal::List(y)) => {
            x.len() == y.len() && x.iter().zip(y.iter()).all(|(a, b)| eq(a, b))
        }
        (OnoVal::Adt { tag: t1, fields: f1 }, OnoVal::Adt { tag: t2, fields: f2 }) => {
            t1 == t2
                && f1.len() == f2.len()
                && f1
                    .iter()
                    .zip(f2.iter())
                    .all(|((k1, v1), (k2, v2))| k1 == k2 && eq(v1, v2))
        }
        (OnoVal::Record(f1), OnoVal::Record(f2)) => {
            f1.len() == f2.len()
                && f1
                    .iter()
                    .zip(f2.iter())
                    .all(|((k1, v1), (k2, v2))| k1 == k2 && eq(v1, v2))
        }
        (OnoVal::Fn(a), OnoVal::Fn(b)) => Rc::ptr_eq(&a.f, &b.f),
        _ => false,
    }
}

pub fn call(f: &OnoVal, args: &[OnoVal]) -> OnoVal {
    match f {
        OnoVal::Fn(fun) => (fun.f)(args),
        _ => panic_msg("call of non-function"),
    }
}
pub fn call1(f: &OnoVal, a0: OnoVal) -> OnoVal {
    call(f, &[a0])
}
pub fn call2(f: &OnoVal, a0: OnoVal, a1: OnoVal) -> OnoVal {
    call(f, &[a0, a1])
}
pub fn call3(f: &OnoVal, a0: OnoVal, a1: OnoVal, a2: OnoVal) -> OnoVal {
    call(f, &[a0, a1, a2])
}
pub fn call4(f: &OnoVal, a0: OnoVal, a1: OnoVal, a2: OnoVal, a3: OnoVal) -> OnoVal {
    call(f, &[a0, a1, a2, a3])
}

// ── prop / panic ───────────────────────────────────────────────────────

thread_local! {
    static ARGV: RefCell<Vec<String>> = const { RefCell::new(Vec::new()) };
    /// Set when `prop` unwinds a Result Err via a controlled panic marker.
    static PROP_ERR: RefCell<Option<OnoVal>> = const { RefCell::new(None) };
}

/// Zero-sized marker for `?` propagation (does not need to carry OnoVal).
#[derive(Debug)]
struct PropMarker;

pub fn rt_init(args: impl IntoIterator<Item = String>) {
    ARGV.with(|a| {
        *a.borrow_mut() = args.into_iter().collect();
    });
}

pub fn rt_args() -> Vec<String> {
    ARGV.with(|a| a.borrow().clone())
}

pub fn panic_msg(msg: &str) -> ! {
    eprintln!("panic: {msg}");
    std::process::exit(1);
}

pub fn panic_val(msg: &OnoVal) -> ! {
    match msg {
        OnoVal::Str(s) => panic_msg(s),
        other => {
            eprintln!("panic: {}", inspect(other));
            std::process::exit(1);
        }
    }
}

/// `try` / `?`: unwrap Ok, or unwind with a marker after stashing Err.
pub fn prop(result: OnoVal) -> OnoVal {
    if is_ok(&result) {
        return payload_value(&result);
    }
    if is_err(&result) {
        PROP_ERR.with(|c| *c.borrow_mut() = Some(result));
        panic::panic_any(PropMarker);
    }
    panic_msg("try on non-Result");
}

/// Run a function body, catching `?` propagation as a returned Err value.
pub fn with_prop<F>(body: F) -> OnoVal
where
    F: FnOnce() -> OnoVal,
{
    PROP_ERR.with(|c| *c.borrow_mut() = None);
    match panic::catch_unwind(AssertUnwindSafe(body)) {
        Ok(v) => v,
        Err(payload) => {
            if payload.downcast_ref::<PropMarker>().is_some() {
                return PROP_ERR
                    .with(|c| c.borrow_mut().take())
                    .unwrap_or_else(|| v_err(v_string("prop without error")));
            }
            panic::resume_unwind(payload);
        }
    }
}

pub fn inspect(v: &OnoVal) -> String {
    inspect_depth(v, 0)
}

fn inspect_depth(v: &OnoVal, depth: usize) -> String {
    if depth > 32 {
        return "<…>".into();
    }
    match v {
        OnoVal::Bool(true) => "true".into(),
        OnoVal::Bool(false) => "false".into(),
        OnoVal::Int(i) => i.to_string(),
        OnoVal::Float(f) => format!("{f}"),
        OnoVal::Null => "null".into(),
        OnoVal::Str(s) => format!("\"{s}\""),
        OnoVal::Bytes(b) => format!("<bytes {}>", b.len()),
        OnoVal::List(xs) => {
            let parts: Vec<_> = xs.iter().map(|x| inspect_depth(x, depth + 1)).collect();
            format!("[{}]", parts.join(", "))
        }
        OnoVal::Adt { tag, fields } => {
            if fields.is_empty() {
                return tag.to_string();
            }
            if fields.len() == 1 && fields[0].0.as_ref() == "value" {
                return format!("{tag}({})", inspect_depth(&fields[0].1, depth + 1));
            }
            let parts: Vec<_> = fields
                .iter()
                .map(|(k, val)| format!("{k}: {}", inspect_depth(val, depth + 1)))
                .collect();
            format!("{tag}({})", parts.join(", "))
        }
        OnoVal::Record(fields) => {
            let parts: Vec<_> = fields
                .iter()
                .map(|(k, val)| format!("{k}: {}", inspect_depth(val, depth + 1)))
                .collect();
            format!("{{ {} }}", parts.join(", "))
        }
        OnoVal::Fn(_) => "<function>".into(),
    }
}

// ── safe int arithmetic ────────────────────────────────────────────────

const MAX_SAFE: i64 = 9_007_199_254_740_991;
const MIN_SAFE: i64 = -9_007_199_254_740_991;

fn fits_safe(x: i64) -> bool {
    (MIN_SAFE..=MAX_SAFE).contains(&x)
}

pub fn num_add_int(l: &OnoVal, r: &OnoVal) -> OnoVal {
    let a = as_int(l);
    let b = as_int(r);
    match a.checked_add(b) {
        Some(x) if fits_safe(x) => v_ok(v_int(x)),
        _ => v_err(v_overflow()),
    }
}
pub fn num_sub_int(l: &OnoVal, r: &OnoVal) -> OnoVal {
    let a = as_int(l);
    let b = as_int(r);
    match a.checked_sub(b) {
        Some(x) if fits_safe(x) => v_ok(v_int(x)),
        _ => v_err(v_overflow()),
    }
}
pub fn num_mul_int(l: &OnoVal, r: &OnoVal) -> OnoVal {
    let a = as_int(l);
    let b = as_int(r);
    match a.checked_mul(b) {
        Some(x) if fits_safe(x) => v_ok(v_int(x)),
        _ => v_err(v_overflow()),
    }
}
pub fn num_div_int(l: &OnoVal, r: &OnoVal) -> OnoVal {
    let a = as_int(l);
    let b = as_int(r);
    if b == 0 {
        return v_err(v_div_by_zero());
    }
    match a.checked_div(b) {
        Some(x) if fits_safe(x) => v_ok(v_int(x)),
        _ => v_err(v_overflow()),
    }
}
pub fn num_rem_int(l: &OnoVal, r: &OnoVal) -> OnoVal {
    let a = as_int(l);
    let b = as_int(r);
    if b == 0 {
        return v_err(v_div_by_zero());
    }
    v_ok(v_int(a % b))
}
pub fn num_neg_int(v: &OnoVal) -> OnoVal {
    let a = as_int(v);
    match a.checked_neg() {
        Some(x) if fits_safe(x) => v_ok(v_int(x)),
        _ => v_err(v_overflow()),
    }
}

pub fn template_default(parts: &OnoVal, holes: &OnoVal) -> OnoVal {
    let pn = list_len(parts);
    let hn = list_len(holes);
    let mut out = String::new();
    for i in 0..pn {
        out.push_str(as_str(&list_get(parts, i)));
        if i < hn {
            let h = list_get(holes, i);
            match &h {
                OnoVal::Str(s) => out.push_str(s),
                other => out.push_str(&inspect(other)),
            }
        }
    }
    v_string(&out)
}

/// UTF-8 code-point length.
pub fn utf8_cp_len(s: &str) -> usize {
    s.chars().count()
}
pub fn utf8_byte_index_for_cp(s: &str, cp_index: usize) -> usize {
    s.char_indices()
        .nth(cp_index)
        .map(|(i, _)| i)
        .unwrap_or(s.len())
}
