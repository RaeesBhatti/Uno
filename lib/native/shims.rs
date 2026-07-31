//! Stdlib shim implementations for `ono:*` packages on the native target.

use super::value::*;

fn need<'a>(args: &'a [OnoVal], n: usize) -> &'a [OnoVal] {
    if args.len() < n {
        panic_msg("shim arity");
    }
    args
}

// ── list / log ─────────────────────────────────────────────────────────
pub fn shim_list_prepend(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 2);
    v_list_prepend(a[0].clone(), a[1].clone())
}
pub fn shim_log_info(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 1);
    println!("{}", as_str(&a[0]));
    v_logged()
}
pub fn shim_log_warn(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 1);
    eprintln!("{}", as_str(&a[0]));
    v_logged()
}
pub fn shim_log_error(args: &[OnoVal]) -> OnoVal {
    shim_log_warn(args)
}

// ── string ─────────────────────────────────────────────────────────────
pub fn shim_string_length(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 1);
    v_int(utf8_cp_len(as_str(&a[0])) as i64)
}
pub fn shim_string_utf16_length(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 1);
    let n: usize = as_str(&a[0]).encode_utf16().count();
    v_int(n as i64)
}
pub fn shim_string_utf8_byte_length(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 1);
    v_int(as_str(&a[0]).len() as i64)
}
pub fn shim_string_utf8_prefix(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 2);
    let s = as_str(&a[0]);
    let n = as_int(&a[1]);
    if n < 0 {
        return v_err(v_nullary("InvalidLength"));
    }
    let n = n as usize;
    if n > s.len() {
        return v_err(v_nullary("ShortInput"));
    }
    v_ok(v_string(&s[..n]))
}
pub fn shim_string_slice(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 3);
    let s = as_str(&a[0]);
    let cps: Vec<char> = s.chars().collect();
    let mut from = as_int(&a[1]).max(0) as usize;
    let mut to = as_int(&a[2]).max(0) as usize;
    if from > cps.len() {
        from = cps.len();
    }
    if to < from {
        to = from;
    }
    if to > cps.len() {
        to = cps.len();
    }
    v_string(&cps[from..to].iter().collect::<String>())
}
pub fn shim_string_compare(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 2);
    match as_str(&a[0]).cmp(as_str(&a[1])) {
        std::cmp::Ordering::Less => v_less(),
        std::cmp::Ordering::Equal => v_equal(),
        std::cmp::Ordering::Greater => v_greater(),
    }
}
pub fn shim_string_concat(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 2);
    v_string(&(as_str(&a[0]).to_string() + as_str(&a[1])))
}
pub fn shim_string_add(args: &[OnoVal]) -> OnoVal {
    shim_string_concat(args)
}
pub fn shim_string_eq(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 2);
    v_bool(eq(&a[0], &a[1]))
}
pub fn shim_string_lt(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 2);
    v_bool(as_str(&a[0]) < as_str(&a[1]))
}
pub fn shim_string_le(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 2);
    v_bool(as_str(&a[0]) <= as_str(&a[1]))
}
pub fn shim_string_gt(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 2);
    v_bool(as_str(&a[0]) > as_str(&a[1]))
}
pub fn shim_string_ge(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 2);
    v_bool(as_str(&a[0]) >= as_str(&a[1]))
}

// ── int ────────────────────────────────────────────────────────────────
pub fn shim_int_add(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 2);
    num_add_int(&a[0], &a[1])
}
pub fn shim_int_sub(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 2);
    num_sub_int(&a[0], &a[1])
}
pub fn shim_int_mul(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 2);
    num_mul_int(&a[0], &a[1])
}
pub fn shim_int_div(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 2);
    num_div_int(&a[0], &a[1])
}
pub fn shim_int_rem(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 2);
    num_rem_int(&a[0], &a[1])
}
pub fn shim_int_neg(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 1);
    num_neg_int(&a[0])
}
pub fn shim_int_eq(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 2);
    v_bool(eq(&a[0], &a[1]))
}
pub fn shim_int_lt(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 2);
    v_bool(as_int(&a[0]) < as_int(&a[1]))
}
pub fn shim_int_le(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 2);
    v_bool(as_int(&a[0]) <= as_int(&a[1]))
}
pub fn shim_int_gt(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 2);
    v_bool(as_int(&a[0]) > as_int(&a[1]))
}
pub fn shim_int_ge(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 2);
    v_bool(as_int(&a[0]) >= as_int(&a[1]))
}
pub fn shim_int_to_string(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 1);
    v_string(&as_int(&a[0]).to_string())
}
pub fn shim_int_to_float(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 1);
    v_float(as_int(&a[0]) as f64)
}
pub fn shim_int_from_string(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 1);
    let s = as_str(&a[0]);
    if s.is_empty() || !(s.bytes().all(|b| b.is_ascii_digit() || b == b'-') && s != "-") {
        // simple integer text
    }
    match s.parse::<i64>() {
        Ok(n) if (-9_007_199_254_740_991..=9_007_199_254_740_991).contains(&n) => v_ok(v_int(n)),
        _ => v_err(v_invalid_int()),
    }
}
pub fn shim_int_widen(args: &[OnoVal]) -> OnoVal {
    need(args, 1)[0].clone()
}

// ── float ──────────────────────────────────────────────────────────────
fn f_bin(args: &[OnoVal], op: fn(f64, f64) -> f64, is_div: bool) -> OnoVal {
    let a = need(args, 2);
    let x = as_float(&a[0]);
    let y = as_float(&a[1]);
    if is_div && y == 0.0 {
        return v_err(v_div_by_zero());
    }
    let r = op(x, y);
    if r.is_finite() {
        v_ok(v_float(r))
    } else {
        v_err(v_overflow())
    }
}
pub fn shim_float_add(args: &[OnoVal]) -> OnoVal {
    f_bin(args, |a, b| a + b, false)
}
pub fn shim_float_sub(args: &[OnoVal]) -> OnoVal {
    f_bin(args, |a, b| a - b, false)
}
pub fn shim_float_mul(args: &[OnoVal]) -> OnoVal {
    f_bin(args, |a, b| a * b, false)
}
pub fn shim_float_div(args: &[OnoVal]) -> OnoVal {
    f_bin(args, |a, b| a / b, true)
}
pub fn shim_float_rem(args: &[OnoVal]) -> OnoVal {
    f_bin(args, |a, b| a % b, true)
}
pub fn shim_float_neg(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 1);
    let r = -as_float(&a[0]);
    if r.is_finite() {
        v_ok(v_float(r))
    } else {
        v_err(v_overflow())
    }
}
pub fn shim_float_eq(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 2);
    v_bool(as_float(&a[0]) == as_float(&a[1]))
}
pub fn shim_float_lt(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 2);
    v_bool(as_float(&a[0]) < as_float(&a[1]))
}
pub fn shim_float_le(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 2);
    v_bool(as_float(&a[0]) <= as_float(&a[1]))
}
pub fn shim_float_gt(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 2);
    v_bool(as_float(&a[0]) > as_float(&a[1]))
}
pub fn shim_float_ge(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 2);
    v_bool(as_float(&a[0]) >= as_float(&a[1]))
}
pub fn shim_float_to_string(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 1);
    v_string(&format!("{}", as_float(&a[0])))
}
pub fn shim_float_from_host(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 1);
    let f = as_float(&a[0]);
    if f.is_nan() {
        return v_err(v_nullary("NaN"));
    }
    if f.is_infinite() {
        return v_err(v_nullary("Infinity"));
    }
    v_ok(v_float(f))
}

// ── fixed widths ───────────────────────────────────────────────────────
fn range_bin(
    args: &[OnoVal],
    lo: i64,
    hi: i64,
    op: fn(i64, i64) -> Option<i64>,
) -> OnoVal {
    let a = need(args, 2);
    match op(as_int(&a[0]), as_int(&a[1])) {
        Some(r) if (lo..=hi).contains(&r) => v_ok(v_int(r)),
        Some(_) => v_err(v_overflow()),
        None => v_err(v_overflow()),
    }
}
fn range_div(args: &[OnoVal], lo: i64, hi: i64) -> OnoVal {
    let a = need(args, 2);
    let x = as_int(&a[0]);
    let y = as_int(&a[1]);
    if y == 0 {
        return v_err(v_div_by_zero());
    }
    match x.checked_div(y) {
        Some(r) if (lo..=hi).contains(&r) => v_ok(v_int(r)),
        _ => v_err(v_overflow()),
    }
}
fn range_rem(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 2);
    let y = as_int(&a[1]);
    if y == 0 {
        return v_err(v_div_by_zero());
    }
    v_ok(v_int(as_int(&a[0]) % y))
}
fn range_neg(args: &[OnoVal], lo: i64, hi: i64) -> OnoVal {
    let a = need(args, 1);
    match as_int(&a[0]).checked_neg() {
        Some(r) if (lo..=hi).contains(&r) => v_ok(v_int(r)),
        _ => v_err(v_overflow()),
    }
}
fn range_from(args: &[OnoVal], lo: i64, hi: i64) -> OnoVal {
    let a = need(args, 1);
    let x = as_int(&a[0]);
    if (lo..=hi).contains(&x) {
        v_ok(v_int(x))
    } else {
        v_err(v_out_of_range())
    }
}
fn range_cmp(args: &[OnoVal], mode: u8) -> OnoVal {
    let a = need(args, 2);
    let x = as_int(&a[0]);
    let y = as_int(&a[1]);
    v_bool(match mode {
        0 => x == y,
        1 => x < y,
        2 => x <= y,
        3 => x > y,
        _ => x >= y,
    })
}
fn range_to_string(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 1);
    v_string(&as_int(&a[0]).to_string())
}

// Expand manually for each width (no paste crate).
macro_rules! define_fixed {
    ($add:ident, $sub:ident, $mul:ident, $div:ident, $rem:ident, $neg:ident,
     $eq:ident, $lt:ident, $le:ident, $gt:ident, $ge:ident, $from:ident, $to:ident, $ts:ident,
     $lo:expr, $hi:expr) => {
        pub fn $add(args: &[OnoVal]) -> OnoVal {
            range_bin(args, $lo, $hi, i64::checked_add)
        }
        pub fn $sub(args: &[OnoVal]) -> OnoVal {
            range_bin(args, $lo, $hi, i64::checked_sub)
        }
        pub fn $mul(args: &[OnoVal]) -> OnoVal {
            range_bin(args, $lo, $hi, i64::checked_mul)
        }
        pub fn $div(args: &[OnoVal]) -> OnoVal {
            range_div(args, $lo, $hi)
        }
        pub fn $rem(args: &[OnoVal]) -> OnoVal {
            range_rem(args)
        }
        pub fn $neg(args: &[OnoVal]) -> OnoVal {
            range_neg(args, $lo, $hi)
        }
        pub fn $eq(args: &[OnoVal]) -> OnoVal {
            range_cmp(args, 0)
        }
        pub fn $lt(args: &[OnoVal]) -> OnoVal {
            range_cmp(args, 1)
        }
        pub fn $le(args: &[OnoVal]) -> OnoVal {
            range_cmp(args, 2)
        }
        pub fn $gt(args: &[OnoVal]) -> OnoVal {
            range_cmp(args, 3)
        }
        pub fn $ge(args: &[OnoVal]) -> OnoVal {
            range_cmp(args, 4)
        }
        pub fn $from(args: &[OnoVal]) -> OnoVal {
            range_from(args, $lo, $hi)
        }
        pub fn $to(args: &[OnoVal]) -> OnoVal {
            need(args, 1)[0].clone()
        }
        pub fn $ts(args: &[OnoVal]) -> OnoVal {
            range_to_string(args)
        }
    };
}

define_fixed!(
    shim_uint_add, shim_uint_sub, shim_uint_mul, shim_uint_div, shim_uint_rem, shim_uint_neg,
    shim_uint_eq, shim_uint_lt, shim_uint_le, shim_uint_gt, shim_uint_ge, shim_uint_from_int,
    shim_uint_to_int, shim_uint_to_string, 0, 9_007_199_254_740_991
);
define_fixed!(
    shim_u8_add, shim_u8_sub, shim_u8_mul, shim_u8_div, shim_u8_rem, shim_u8_neg,
    shim_u8_eq, shim_u8_lt, shim_u8_le, shim_u8_gt, shim_u8_ge, shim_u8_from_int,
    shim_u8_to_int, shim_u8_to_string, 0, 255
);
define_fixed!(
    shim_u16_add, shim_u16_sub, shim_u16_mul, shim_u16_div, shim_u16_rem, shim_u16_neg,
    shim_u16_eq, shim_u16_lt, shim_u16_le, shim_u16_gt, shim_u16_ge, shim_u16_from_int,
    shim_u16_to_int, shim_u16_to_string, 0, 65535
);
define_fixed!(
    shim_u32_add, shim_u32_sub, shim_u32_mul, shim_u32_div, shim_u32_rem, shim_u32_neg,
    shim_u32_eq, shim_u32_lt, shim_u32_le, shim_u32_gt, shim_u32_ge, shim_u32_from_int,
    shim_u32_to_int, shim_u32_to_string, 0, 4_294_967_295
);
define_fixed!(
    shim_i32_add, shim_i32_sub, shim_i32_mul, shim_i32_div, shim_i32_rem, shim_i32_neg,
    shim_i32_eq, shim_i32_lt, shim_i32_le, shim_i32_gt, shim_i32_ge, shim_i32_from_int,
    shim_i32_to_int, shim_i32_to_string, -2_147_483_648, 2_147_483_647
);

// ── bytes ──────────────────────────────────────────────────────────────
pub fn shim_bytes_empty(_args: &[OnoVal]) -> OnoVal {
    v_bytes(&[])
}
pub fn shim_bytes_length(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 1);
    match &a[0] {
        OnoVal::Bytes(b) => v_int(b.len() as i64),
        _ => panic_msg("bytes.length"),
    }
}
pub fn shim_bytes_concat(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 2);
    match (&a[0], &a[1]) {
        (OnoVal::Bytes(x), OnoVal::Bytes(y)) => {
            let mut v = Vec::with_capacity(x.len() + y.len());
            v.extend_from_slice(x);
            v.extend_from_slice(y);
            v_bytes(&v)
        }
        _ => panic_msg("bytes.concat"),
    }
}
pub fn shim_bytes_slice(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 3);
    match &a[0] {
        OnoVal::Bytes(b) => {
            let mut from = as_int(&a[1]).max(0) as usize;
            let mut to = as_int(&a[2]).max(0) as usize;
            if from > b.len() {
                from = b.len();
            }
            if to < from {
                to = from;
            }
            if to > b.len() {
                to = b.len();
            }
            v_bytes(&b[from..to])
        }
        _ => panic_msg("bytes.slice"),
    }
}
pub fn shim_bytes_get(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 2);
    match &a[0] {
        OnoVal::Bytes(b) => {
            let at = as_int(&a[1]);
            if at < 0 || at as usize >= b.len() {
                v_none()
            } else {
                v_some(v_int(b[at as usize] as i64))
            }
        }
        _ => panic_msg("bytes.get"),
    }
}
pub fn shim_bytes_from_utf8(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 1);
    v_bytes(as_str(&a[0]).as_bytes())
}
pub fn shim_bytes_to_utf8(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 1);
    match &a[0] {
        OnoVal::Bytes(b) => match std::str::from_utf8(b) {
            Ok(s) => v_some(v_string(s)),
            Err(_) => v_none(),
        },
        _ => panic_msg("bytes.toUtf8"),
    }
}
pub fn shim_bytes_from_int_list(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 1);
    let n = list_len(&a[0]);
    let mut buf = Vec::with_capacity(n);
    for i in 0..n {
        let v = as_int(&list_get(&a[0], i));
        if !(0..=255).contains(&v) {
            panic_msg("fromIntList out of range");
        }
        buf.push(v as u8);
    }
    v_bytes(&buf)
}
pub fn shim_bytes_to_int_list(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 1);
    match &a[0] {
        OnoVal::Bytes(b) => v_list(b.iter().map(|x| v_int(*x as i64)).collect()),
        _ => panic_msg("bytes.toIntList"),
    }
}
pub fn shim_bytes_u8(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 1);
    v_bytes(&[(as_int(&a[0]) as u8)])
}
pub fn shim_bytes_i32_be(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 1);
    let v = as_int(&a[0]) as u32;
    v_bytes(&[(v >> 24) as u8, (v >> 16) as u8, (v >> 8) as u8, v as u8])
}
pub fn shim_bytes_i16_be(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 1);
    let v = as_int(&a[0]) as u16;
    v_bytes(&[(v >> 8) as u8, v as u8])
}
pub fn shim_bytes_read_i32_be(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 2);
    match &a[0] {
        OnoVal::Bytes(b) => {
            let at = as_int(&a[1]);
            if at < 0 || at as usize + 4 > b.len() {
                return v_err(v_out_of_range());
            }
            let i = at as usize;
            let v = i32::from_be_bytes([b[i], b[i + 1], b[i + 2], b[i + 3]]);
            v_ok(v_int(v as i64))
        }
        _ => panic_msg("readI32Be"),
    }
}
pub fn shim_bytes_read_i16_be(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 2);
    match &a[0] {
        OnoVal::Bytes(b) => {
            let at = as_int(&a[1]);
            if at < 0 || at as usize + 2 > b.len() {
                return v_err(v_out_of_range());
            }
            let i = at as usize;
            let v = i16::from_be_bytes([b[i], b[i + 1]]);
            v_ok(v_int(v as i64))
        }
        _ => panic_msg("readI16Be"),
    }
}
pub fn shim_bytes_read_u8(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 2);
    match &a[0] {
        OnoVal::Bytes(b) => {
            let at = as_int(&a[1]);
            if at < 0 || at as usize >= b.len() {
                return v_err(v_out_of_range());
            }
            v_ok(v_int(b[at as usize] as i64))
        }
        _ => panic_msg("readU8"),
    }
}

// ── json ───────────────────────────────────────────────────────────────
pub fn shim_json_parse(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 1);
    match parse_json(as_str(&a[0])) {
        Ok(v) => v_ok(v),
        Err(e) => v_err(v_decode_error("", &e)),
    }
}
pub fn shim_json_stringify(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 1);
    v_string(&stringify_json(&a[0]))
}
pub fn shim_json_string(args: &[OnoVal]) -> OnoVal {
    need(args, 1)[0].clone()
}
pub fn shim_json_int(args: &[OnoVal]) -> OnoVal {
    need(args, 1)[0].clone()
}
pub fn shim_json_bool(args: &[OnoVal]) -> OnoVal {
    need(args, 1)[0].clone()
}
pub fn shim_json_null_value(_args: &[OnoVal]) -> OnoVal {
    v_null()
}
pub fn shim_json_array(args: &[OnoVal]) -> OnoVal {
    need(args, 1)[0].clone()
}
pub fn shim_json_object(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 1);
    let dict = &a[0];
    if has_field(dict, "entries") {
        let entries = field(dict, "entries");
        let n = list_len(&entries);
        let mut keys = Vec::new();
        let mut vals = Vec::new();
        for i in 0..n {
            let e = list_get(&entries, i);
            keys.push(as_str(&field(&e, "key")).to_string());
            vals.push(field(&e, "value"));
        }
        let key_refs: Vec<&str> = keys.iter().map(|s| s.as_str()).collect();
        return v_record(&key_refs, &vals);
    }
    dict.clone()
}

fn parse_json(s: &str) -> Result<OnoVal, String> {
    let mut p = JsonP {
        s,
        i: 0,
        err: None,
    };
    let v = p.parse()?;
    p.skip();
    if p.i < s.len() {
        return Err("trailing".into());
    }
    Ok(v)
}

struct JsonP<'a> {
    s: &'a str,
    i: usize,
    #[allow(dead_code)] err: Option<String>,
}
impl<'a> JsonP<'a> {
    fn skip(&mut self) {
        while self.i < self.s.len() && self.s.as_bytes()[self.i].is_ascii_whitespace() {
            self.i += 1;
        }
    }
    fn peek(&mut self) -> Option<u8> {
        self.skip();
        self.s.as_bytes().get(self.i).copied()
    }
    fn take(&mut self, c: u8) -> bool {
        if self.peek() == Some(c) {
            self.i += 1;
            true
        } else {
            false
        }
    }
    fn parse(&mut self) -> Result<OnoVal, String> {
        match self.peek() {
            Some(b'"') => self.string(),
            Some(b'{') => {
                self.i += 1;
                let mut keys = Vec::new();
                let mut vals = Vec::new();
                self.skip();
                if self.take(b'}') {
                    return Ok(v_record(&[], &[]));
                }
                loop {
                    let k = self.string()?;
                    if !self.take(b':') {
                        return Err("expected :".into());
                    }
                    let v = self.parse()?;
                    keys.push(as_str(&k).to_string());
                    vals.push(v);
                    self.skip();
                    if self.take(b'}') {
                        break;
                    }
                    if !self.take(b',') {
                        return Err("expected ,".into());
                    }
                }
                let key_refs: Vec<&str> = keys.iter().map(|s| s.as_str()).collect();
                Ok(v_record(&key_refs, &vals))
            }
            Some(b'[') => {
                self.i += 1;
                let mut items = Vec::new();
                self.skip();
                if self.take(b']') {
                    return Ok(v_list_empty());
                }
                loop {
                    items.push(self.parse()?);
                    self.skip();
                    if self.take(b']') {
                        break;
                    }
                    if !self.take(b',') {
                        return Err("expected ,".into());
                    }
                }
                Ok(v_list(items))
            }
            Some(b't') if self.s[self.i..].starts_with("true") => {
                self.i += 4;
                Ok(v_bool(true))
            }
            Some(b'f') if self.s[self.i..].starts_with("false") => {
                self.i += 5;
                Ok(v_bool(false))
            }
            Some(b'n') if self.s[self.i..].starts_with("null") => {
                self.i += 4;
                Ok(v_null())
            }
            Some(b'-') | Some(b'0'..=b'9') => self.number(),
            _ => Err("invalid json".into()),
        }
    }
    fn string(&mut self) -> Result<OnoVal, String> {
        if !self.take(b'"') {
            return Err("expected string".into());
        }
        let mut out = String::new();
        let bytes = self.s.as_bytes();
        while self.i < bytes.len() {
            let c = bytes[self.i];
            self.i += 1;
            if c == b'"' {
                return Ok(v_string(&out));
            }
            if c == b'\\' && self.i < bytes.len() {
                let e = bytes[self.i];
                self.i += 1;
                match e {
                    b'"' | b'\\' | b'/' => out.push(e as char),
                    b'n' => out.push('\n'),
                    b'r' => out.push('\r'),
                    b't' => out.push('\t'),
                    b'b' => out.push('\u{0008}'),
                    b'f' => out.push('\u{000c}'),
                    b'u' => {
                        self.i = (self.i + 4).min(bytes.len());
                        out.push('?');
                    }
                    _ => out.push(e as char),
                }
            } else {
                out.push(c as char);
            }
        }
        Err("unterminated string".into())
    }
    fn number(&mut self) -> Result<OnoVal, String> {
        self.skip();
        let start = self.i;
        let bytes = self.s.as_bytes();
        if self.i < bytes.len() && (bytes[self.i] == b'-' || bytes[self.i] == b'+') {
            self.i += 1;
        }
        while self.i < bytes.len() && bytes[self.i].is_ascii_digit() {
            self.i += 1;
        }
        let mut is_float = false;
        if self.i < bytes.len() && bytes[self.i] == b'.' {
            is_float = true;
            self.i += 1;
            while self.i < bytes.len() && bytes[self.i].is_ascii_digit() {
                self.i += 1;
            }
        }
        if self.i < bytes.len() && (bytes[self.i] == b'e' || bytes[self.i] == b'E') {
            is_float = true;
            self.i += 1;
            if self.i < bytes.len() && (bytes[self.i] == b'+' || bytes[self.i] == b'-') {
                self.i += 1;
            }
            while self.i < bytes.len() && bytes[self.i].is_ascii_digit() {
                self.i += 1;
            }
        }
        let text = &self.s[start..self.i];
        if is_float {
            Ok(v_float(text.parse().map_err(|_| "bad float")?))
        } else {
            Ok(v_int(text.parse().map_err(|_| "bad int")?))
        }
    }
}

fn stringify_json(v: &OnoVal) -> String {
    match v {
        OnoVal::Null => "null".into(),
        OnoVal::Bool(true) => "true".into(),
        OnoVal::Bool(false) => "false".into(),
        OnoVal::Int(i) => i.to_string(),
        OnoVal::Float(f) => format!("{f}"),
        OnoVal::Str(s) => {
            let mut out = String::from("\"");
            for ch in s.chars() {
                match ch {
                    '"' => out.push_str("\\\""),
                    '\\' => out.push_str("\\\\"),
                    '\n' => out.push_str("\\n"),
                    '\r' => out.push_str("\\r"),
                    '\t' => out.push_str("\\t"),
                    c => out.push(c),
                }
            }
            out.push('"');
            out
        }
        OnoVal::List(xs) => {
            let parts: Vec<_> = xs.iter().map(stringify_json).collect();
            format!("[{}]", parts.join(","))
        }
        OnoVal::Record(fields) => {
            let parts: Vec<_> = fields
                .iter()
                .map(|(k, val)| format!("\"{k}\":{}", stringify_json(val)))
                .collect();
            format!("{{{}}}", parts.join(","))
        }
        OnoVal::Adt { fields, .. } if fields.iter().any(|(k, _)| k.as_ref() == "entries") => {
            let entries = field(v, "entries");
            let n = list_len(&entries);
            let mut parts = Vec::new();
            for i in 0..n {
                let e = list_get(&entries, i);
                let k_val = field(&e, "key");
                let k = as_str(&k_val).to_string();
                let val = field(&e, "value");
                parts.push(format!("\"{k}\":{}", stringify_json(&val)));
            }
            format!("{{{}}}", parts.join(","))
        }
        other => format!("\"{}\"", inspect(other).replace('"', "\\\"")),
    }
}

// ── record / decode / date (minimal) ───────────────────────────────────
pub fn shim_record_has(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 2);
    v_bool(has_field(&a[0], as_str(&a[1])))
}
pub fn shim_record_get(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 2);
    let k = as_str(&a[1]);
    if has_field(&a[0], k) {
        v_some(field(&a[0], k))
    } else {
        v_none()
    }
}

fn dec_string_run(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 1);
    if is_string(&a[0]) {
        v_ok(a[0].clone())
    } else {
        v_err(v_decode_error("", "expected string"))
    }
}
fn dec_int_run(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 1);
    if is_int(&a[0]) {
        v_ok(a[0].clone())
    } else {
        v_err(v_decode_error("", "expected int"))
    }
}
fn dec_bool_run(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 1);
    if is_bool(&a[0]) {
        v_ok(a[0].clone())
    } else {
        v_err(v_decode_error("", "expected bool"))
    }
}
pub fn shim_decode_string(_args: &[OnoVal]) -> OnoVal {
    v_fn(1, dec_string_run)
}
pub fn shim_decode_int(_args: &[OnoVal]) -> OnoVal {
    v_fn(1, dec_int_run)
}
pub fn shim_decode_bool(_args: &[OnoVal]) -> OnoVal {
    v_fn(1, dec_bool_run)
}
pub fn shim_decode_parse(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 2);
    call1(&a[1], a[0].clone())
}
pub fn shim_decode_list(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 1);
    let inner = a[0].clone();
    v_fn(1, move |args| {
        let a = need(args, 1);
        if !is_list(&a[0]) {
            return v_err(v_decode_error("", "expected array"));
        }
        let n = list_len(&a[0]);
        let mut out = Vec::with_capacity(n);
        for i in 0..n {
            let r = call1(&inner, list_get(&a[0], i));
            if is_err(&r) {
                return r;
            }
            out.push(payload_value(&r));
        }
        v_ok(v_list(out))
    })
}
pub fn shim_decode_option(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 1);
    let inner = a[0].clone();
    v_fn(1, move |args| {
        let a = need(args, 1);
        if is_null(&a[0]) {
            return v_ok(v_none());
        }
        let r = call1(&inner, a[0].clone());
        if is_err(&r) {
            return r;
        }
        v_ok(v_some(payload_value(&r)))
    })
}
pub fn shim_decode_map(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 2);
    let inner = a[0].clone();
    let transform = a[1].clone();
    v_fn(1, move |args| {
        let a = need(args, 1);
        let r = call1(&inner, a[0].clone());
        if is_err(&r) {
            return r;
        }
        v_ok(call1(&transform, payload_value(&r)))
    })
}
pub fn shim_decode_attempt(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 2);
    let inner = a[0].clone();
    let with = a[1].clone();
    v_fn(1, move |args| {
        let a = need(args, 1);
        let r = call1(&inner, a[0].clone());
        if is_err(&r) {
            return r;
        }
        let r2 = call1(&with, payload_value(&r));
        if is_err(&r2) {
            return v_err(v_decode_error("", "attempt failed"));
        }
        r2
    })
}
pub fn shim_decode_shape(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 2);
    let ctor = a[0].clone();
    let fields_dec = a[1].clone();
    v_fn(1, move |args| {
        let a = need(args, 1);
        if !is_record(&a[0]) && !is_adt(&a[0]) {
            return v_err(v_decode_error("", "expected object"));
        }
        let (keys, decs): (Vec<String>, Vec<OnoVal>) = match &fields_dec {
            OnoVal::Record(fs) | OnoVal::Adt { fields: fs, .. } => fs
                .iter()
                .map(|(k, v)| (k.to_string(), v.clone()))
                .unzip(),
            _ => (vec![], vec![]),
        };
        let mut vals = Vec::with_capacity(keys.len());
        for (k, d) in keys.iter().zip(decs.iter()) {
            if !has_field(&a[0], k) {
                return v_err(v_decode_error(k, "missing field"));
            }
            let r = call1(d, field(&a[0], k));
            if is_err(&r) {
                return r;
            }
            vals.push(payload_value(&r));
        }
        v_ok(call(&ctor, &vals))
    })
}
pub fn shim_decode_record(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 1);
    let fields_dec = a[0].clone();
    v_fn(1, move |args| {
        let a = need(args, 1);
        let (keys, decs): (Vec<String>, Vec<OnoVal>) = match &fields_dec {
            OnoVal::Record(fs) => fs.iter().map(|(k, v)| (k.to_string(), v.clone())).unzip(),
            _ => (vec![], vec![]),
        };
        let mut vals = Vec::with_capacity(keys.len());
        for (k, d) in keys.iter().zip(decs.iter()) {
            if !has_field(&a[0], k) {
                return v_err(v_decode_error(k, "missing"));
            }
            let r = call1(d, field(&a[0], k));
            if is_err(&r) {
                return r;
            }
            vals.push(payload_value(&r));
        }
        let key_refs: Vec<&str> = keys.iter().map(|s| s.as_str()).collect();
        v_ok(v_record(&key_refs, &vals))
    })
}

fn date_from_ms(ms: i64) -> OnoVal {
    v_shape("Date", &["ms"], &[v_int(ms)])
}
pub fn shim_date_now_ms(_args: &[OnoVal]) -> OnoVal {
    use std::time::{SystemTime, UNIX_EPOCH};
    let ms = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0);
    v_int(ms)
}
pub fn shim_date_now(args: &[OnoVal]) -> OnoVal {
    date_from_ms(as_int(&shim_date_now_ms(args)))
}
pub fn shim_date_from_time(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 1);
    date_from_ms(as_int(&a[0]))
}
pub fn shim_date_parse(args: &[OnoVal]) -> OnoVal {
    let r = shim_int_from_string(args);
    if is_ok(&r) {
        v_ok(date_from_ms(as_int(&payload_value(&r))))
    } else {
        v_err(v_shape("ParseError", &["message"], &[v_string("parse failed")]))
    }
}
pub fn shim_date_utc(_args: &[OnoVal]) -> OnoVal {
    date_from_ms(0)
}
pub fn shim_date_from_local(args: &[OnoVal]) -> OnoVal {
    shim_date_utc(args)
}
pub fn shim_date_get_time(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 1);
    field(&a[0], "ms")
}
pub fn shim_date_value_of(args: &[OnoVal]) -> OnoVal {
    shim_date_get_time(args)
}
pub fn shim_date_get_full_year(args: &[OnoVal]) -> OnoVal {
    // Approximate: not full calendar — return epoch year component via simple math
    let ms = as_int(&shim_date_get_time(args));
    let days = ms / 86_400_000;
    let year = 1970 + days / 365;
    v_int(year)
}
pub fn shim_date_get_month(args: &[OnoVal]) -> OnoVal {
    let _ = args;
    v_int(0)
}
pub fn shim_date_get_date(args: &[OnoVal]) -> OnoVal {
    let _ = args;
    v_int(1)
}
pub fn shim_date_get_day(args: &[OnoVal]) -> OnoVal {
    let _ = args;
    v_int(0)
}
pub fn shim_date_get_hours(args: &[OnoVal]) -> OnoVal {
    let ms = as_int(&shim_date_get_time(args));
    v_int((ms / 3_600_000) % 24)
}
pub fn shim_date_get_minutes(args: &[OnoVal]) -> OnoVal {
    let ms = as_int(&shim_date_get_time(args));
    v_int((ms / 60_000) % 60)
}
pub fn shim_date_get_seconds(args: &[OnoVal]) -> OnoVal {
    let ms = as_int(&shim_date_get_time(args));
    v_int((ms / 1000) % 60)
}
pub fn shim_date_get_milliseconds(args: &[OnoVal]) -> OnoVal {
    let ms = as_int(&shim_date_get_time(args));
    v_int(ms % 1000)
}
