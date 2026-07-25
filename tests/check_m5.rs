//! M5 type-checker II: exhaustiveness, comparability, Dict/Set keys,
//! templates, `?`/`return`/`async`/`await`, and `main` shapes.

use std::path::PathBuf;

use ono::check;
use ono::diag::Code;

fn codes(src: &str) -> Vec<Code> {
    let r = check::check_source("test.ono", src);
    r.diagnostics().iter().map(|d| d.code).collect()
}

fn has_code(src: &str, code: Code) -> bool {
    codes(src).contains(&code)
}

fn check_ok(src: &str) {
    let r = check::check_source("test.ono", src);
    assert!(
        r.diagnostics().is_empty(),
        "expected clean typecheck, got: {:?}",
        r.diagnostics()
            .iter()
            .map(|d| format!("{}: {}", d.code.as_str(), d.message))
            .collect::<Vec<_>>()
    );
}

fn diag_text(src: &str) -> String {
    let r = check::check_source("test.ono", src);
    r.diagnostics()
        .iter()
        .map(|d| format!("{}: {}", d.code.as_str(), d.message))
        .collect::<Vec<_>>()
        .join("\n")
}

// ── Exhaustiveness (E0801) ────────────────────────────────────────────

#[test]
fn e0801_bool_missing_false() {
    let src = r#"
function f(x: Bool): Int {
  match x {
    true => return 1,
  }
}
"#;
    assert!(has_code(src, Code::E0801), "codes: {:?}", codes(src));
}

#[test]
fn bool_true_false_exhaustive() {
    check_ok(
        r#"
function f(x: Bool): Int {
  return match x {
    true => 1,
    false => 0,
  }
}
"#,
    );
}

#[test]
fn e0801_option_missing_none() {
    let src = r#"
function f(x: Option<Int>): Int {
  match x {
    Some(n) => return n,
  }
}
"#;
    assert!(has_code(src, Code::E0801), "codes: {:?}", codes(src));
}

#[test]
fn option_exhaustive_ok() {
    check_ok(
        r#"
function f(x: Option<Int>): Int {
  return match x {
    None => 0,
    Some(n) => n,
  }
}
"#,
    );
}

#[test]
fn e0801_adt_missing_ctor() {
    let src = r#"
type Plan =
  | Free
  | Pro(seats: Int)

function f(p: Plan): Int {
  match p {
    Free => return 0,
  }
}
"#;
    assert!(has_code(src, Code::E0801), "codes: {:?}", codes(src));
}

#[test]
fn adt_all_ctors_ok() {
    check_ok(
        r#"
type Plan =
  | Free
  | Pro(seats: Int)

function f(p: Plan): Int {
  return match p {
    Free => 0,
    Pro(seats) => seats,
  }
}
"#,
    );
}

#[test]
fn guarded_arm_does_not_count() {
    let src = r#"
function f(x: Bool): Int {
  match x {
    true if true => return 1,
    false => return 0,
  }
}
"#;
    // Guarded `true` does not count — missing unguarded `true`.
    assert!(has_code(src, Code::E0801), "codes: {:?}", codes(src));
}

#[test]
fn e0801_int_needs_wildcard() {
    let src = r#"
function f(x: Int): Int {
  match x {
    0 => return 0,
    1 => return 1,
  }
}
"#;
    assert!(has_code(src, Code::E0801), "codes: {:?}", codes(src));
}

#[test]
fn int_with_wildcard_ok() {
    check_ok(
        r#"
function f(x: Int): Int {
  return match x {
    0 => 0,
    _ => 1,
  }
}
"#,
    );
}

#[test]
fn e0801_list_missing_rest() {
    let src = r#"
function f(xs: List<Int>): Int {
  match xs {
    [] => return 0,
    [x] => return x,
  }
}
"#;
    assert!(has_code(src, Code::E0801), "codes: {:?}", codes(src));
}

#[test]
fn list_empty_and_rest_ok() {
    check_ok(
        r#"
function f(xs: List<Int>): Int {
  return match xs {
    [] => 0,
    [x, ...rest] => {
      discard rest
      produce x
    },
  }
}
"#,
    );
}

#[test]
fn e0802_redundant_after_wildcard() {
    let src = r#"
function f(x: Int): Int {
  match x {
    _ => return 0,
    1 => return 1,
  }
}
"#;
    assert!(has_code(src, Code::E0802), "codes: {:?}", codes(src));
}

#[test]
fn e0803_identity_option_match() {
    let src = r#"
function f(o: Option<Int>): Option<Int> {
  return match o | None => None | Some(s) => Some(s)
}
"#;
    assert!(has_code(src, Code::E0803), "text:\n{}", diag_text(src));
}

#[test]
fn e0803_identity_result_match() {
    let src = r#"type Fail = | Fail

function f(r: Result<Int, Fail>): Result<Int, Fail> {
  return match r | Ok(x) => Ok(x) | Err(e) => Err(e)
}
"#;
    assert!(has_code(src, Code::E0803), "text:\n{}", diag_text(src));
}

#[test]
fn e0803_identity_binding_match() {
    // Multi-arm identity rebuild of an ADT (not single-arm E0804).
    let src = r#"
type Flag = On | Off

function f(x: Flag): Flag {
  return match x | On => On | Off => Off
}
"#;
    assert!(has_code(src, Code::E0803), "text:\n{}", diag_text(src));
}

#[test]
fn e0804_single_arm_match() {
    let src = r#"
type Entry = Entry(key: String, value: Int)

function f(e: Entry): String {
  return match e {
    Entry(key: k, value: v) => k,
  }
}
"#;
    assert!(has_code(src, Code::E0804), "text:\n{}", diag_text(src));
}

#[test]
fn e0804_single_arm_bar_form() {
    let src = r#"
function f(x: Int): Int {
  return match x | y => y + 1
}
"#;
    assert!(has_code(src, Code::E0804), "text:\n{}", diag_text(src));
}

#[test]
fn e0803_transforming_match_ok() {
    let src = r#"
function f(o: Option<Int>): Option<Int> {
  return match o
    | None => None
    | Some(s) => match s + 1 | Ok(n) => Some(n) | Err(e) => {
      discard e
      produce None
    }
}
function g(o: Option<Int>): Int {
  return match o | None => 0 | Some(s) => s
}
"#;
    check_ok(src);
}

// ── Or-patterns (R-OR-PATTERN) ────────────────────────────────────────

#[test]
fn or_pattern_string_literals_ok() {
    check_ok(
        r#"
function f(scheme: String): Int {
  return match scheme {
    "ftp" | "http" | "https" => 1,
    _ => 0,
  }
}
"#,
    );
}

#[test]
fn or_pattern_nullary_ctors_exhaust() {
    check_ok(
        r#"
type Method =
  | Get
  | Head
  | Post

function f(m: Method): Int {
  return match m {
    Get | Head => 1,
    Post => 2,
  }
}
"#,
    );
}

#[test]
fn or_pattern_covers_both_bool_lits() {
    check_ok(
        r#"
function f(x: Bool): Int {
  return match x {
    true | false => 1,
  }
}
"#,
    );
}

#[test]
fn or_pattern_consistent_bindings_ok() {
    check_ok(
        r#"
function f(x: Option<Int>): Int {
  return match x {
    Some(n) | Some(n) => n,
    None => 0,
  }
}
"#,
    );
}

#[test]
fn or_pattern_inconsistent_bindings_error() {
    let src = r#"
function f(x: Option<Int>): Int {
  match x {
    Some(n) | None => return 0,
  }
}
"#;
    assert!(
        has_code(src, Code::E0401),
        "codes: {:?}\n{}",
        codes(src),
        diag_text(src)
    );
    let text = diag_text(src);
    assert!(
        text.to_lowercase().contains("bind") || text.contains("or-pattern"),
        "expected binding-consistency message, got:\n{text}"
    );
}

#[test]
fn or_pattern_different_names_error() {
    let src = r#"
function f(x: Option<Int>): Int {
  match x {
    Some(x) | Some(y) => return 0,
    None => return 1,
  }
}
"#;
    assert!(
        has_code(src, Code::E0401),
        "codes: {:?}\n{}",
        codes(src),
        diag_text(src)
    );
}

// ── Equality comparability (E0810) ────────────────────────────────────

#[test]
fn e0810_function_field_not_comparable() {
    let src = r#"
function f(unused: Int): Int {
  discard unused
  let handlers = { onClick: (x: Int) => 0 }
  return if (handlers == handlers) { produce 0 } else { produce 0 }
}
"#;
    assert!(has_code(src, Code::E0810), "text:\n{}", diag_text(src));
    let text = diag_text(src);
    assert!(
        text.contains("onClick") || text.contains("handler"),
        "message should name the field path: {text}"
    );
}

#[test]
fn e0810_task_not_comparable() {
    let src = r#"type Fail = | Fail

async function work(unused: Int): Task<Int, Fail> {
  discard unused
  return Ok(1)
}

function f(unused: Int): Int { return if (work() == work()) { produce 0 } else { produce 0 } }
"#;
    assert!(has_code(src, Code::E0810), "text:\n{}", diag_text(src));
}

#[test]
fn comparable_int_ok() {
    check_ok(
        r#"
function f(unused: Int): Int {
  discard unused
  return if (1 == 2) { produce 1 } else { produce 0 }
}
"#,
    );
}

#[test]
fn e0410_function_must_not_return_bool() {
    let src = r#"
function f(unused: Int): Bool {
  discard unused
  return true
}
"#;
    assert!(has_code(src, Code::E0410), "text:\n{}", diag_text(src));
}

#[test]
fn e0633_equation_to_bool_rejected() {
    let src = r#"
export type Flag = Bool
function f(unused: Int): Flag {
  discard unused
  return true
}
"#;
    assert!(has_code(src, Code::E0633), "text:\n{}", diag_text(src));
}

#[test]
fn e0410_inferred_bool_return() {
    // No `: Bool` annotation — body still solves the return to Bool.
    let src = r#"
function isZero(of: Int) { return of == 0 }
"#;
    assert!(has_code(src, Code::E0410), "text:\n{}", diag_text(src));
}

#[test]
fn e0410_lambda_bool_return() {
    let src = r#"
export function main(): Int {
  let f = (x: Int) => x == 0
  return 0
}
"#;
    assert!(has_code(src, Code::E0410), "text:\n{}", diag_text(src));
}

#[test]
fn e0410_yes_no_return_ok() {
    // Domain 2-nullary ADTs may be function results (R-NO-PROP is Bool-only).
    let src = r#"
type YesNo = Yes | No
function f(unused: Int): YesNo {
  discard unused
  return Yes
}
"#;
    check_ok(src);
}

#[test]
fn e0410_true_false_adt_return_ok() {
    let src = r#"
type Flag = True | False
function f(unused: Int): Flag {
  discard unused
  return True
}
"#;
    check_ok(src);
}

#[test]
fn e0410_on_off_return_ok() {
    let src = r#"
type Switch = On | Off
function f(unused: Int): Switch {
  discard unused
  return On
}
"#;
    check_ok(src);
}

#[test]
fn e0410_success_failure_return_ok() {
    let src = r#"
type Outcome = Success | Failure
function f(unused: Int): Outcome {
  discard unused
  return Success
}
"#;
    check_ok(src);
}

#[test]
fn e0410_domain_two_ctor_return_ok() {
    let src = r#"
type Connection = Close | KeepAlive
function connectionFor(unused: Int): Connection {
  discard unused
  return Close
}
"#;
    check_ok(src);
}

#[test]
fn e0410_domain_two_ctor_param_and_return_ok() {
    let src = r#"
type Connection = Close | KeepAlive
function label(of: Connection): String {
  return match of | Close => "close" | KeepAlive => "keep-alive"
}
function flip(of: Connection): Connection {
  return match of | Close => KeepAlive | KeepAlive => Close
}
function useLocal(unused: Int): String {
  discard unused
  let c: Connection = Close
  return label(of: flip(of: c))
}
"#;
    check_ok(src);
}

#[test]
fn e0410_option_result_ok() {
    let src = r#"type Fail = | Fail

function maybe(of: Int): Option<Int> {
  if (of == 0) { return None } else { return Some(of) }
}
function either(of: Int): Result<Int, Fail> {
  if (of == 0) { return Err(Fail) } else { return Ok(of) }
}
"#;
    check_ok(src);
}

#[test]
fn e0410_single_nullary_ok() {
    let src = r#"
type DoneLocal = | DoneLocal
function f(unused: Int): DoneLocal {
  discard unused
  return DoneLocal
}
"#;
    check_ok(src);
}

#[test]
fn e0410_payload_two_ctor_ok() {
    // Both ctors with payloads — not a pure proposition.
    let src = r#"
type Choice = Left(Int) | Right(Int)
function f(unused: Int): Choice {
  discard unused
  return Left(1)
}
"#;
    check_ok(src);
}

// ── Dict/Set keys (E0811) — types from ono:dict / ono:set ─────────────

#[test]
fn e0811_dict_float_key() {
    let src = r#"
import { type Dict } from "ono:dict"
function f(d: Dict<Float, Int>): Int { return 0 }
"#;
    assert!(has_code(src, Code::E0811), "codes: {:?}", codes(src));
}

#[test]
fn e0811_set_float_element() {
    let src = r#"
import { type Set } from "ono:set"
function f(s: Set<Float>): Int { return 0 }
"#;
    assert!(has_code(src, Code::E0811), "codes: {:?}", codes(src));
}

#[test]
fn dict_string_key_ok() {
    check_ok(
        r#"
import { type Dict } from "ono:dict"
function f(d: Dict<String, Int>): Int {
  discard d
  return 0
}
"#,
    );
}

#[test]
fn e0633_dict_key_equation_rejected() {
    let src = r#"
import { type Dict } from "ono:dict"
type UserId = Int

function f(d: Dict<UserId, String>): Int { return 0 }
"#;
    assert!(has_code(src, Code::E0633), "codes: {:?}", codes(src));
}

// ── toBool (R-TOBOOL) ─────────────────────────────────────────────────

#[test]
fn to_bool_language_bool_ok() {
    check_ok(
        r#"
function f(a: Bool, b: Bool): Int {
  return if (a && b || !a) { produce 1 } else { produce 0 }
}
"#,
    );
}

#[test]
fn to_bool_user_type_ok() {
    check_ok(
        r#"
export type Flag = Flag(on: Bool)

export function toBool(of: Flag): Bool {
  return of.on
}

function f(x: Flag, y: Flag): Int {
  return if (x && y && !x) { produce 1 } else { produce 0 }
}
"#,
    );
}

#[test]
fn to_bool_missing_errors() {
    let src = r#"
export type Flag = Flag(on: Bool)

function f(x: Flag): Int {
  return if (!x) { produce 1 } else { produce 0 }
}
"#;
    let text = diag_text(src);
    assert!(
        text.contains("toBool") || has_code(src, Code::E0401),
        "text:\n{text}"
    );
}

// ── Arithmetic overloads (R-ARITH-OVERLOAD) ────────────────────────────

#[test]
fn arith_user_type_add_ok() {
    check_ok(
        r#"
export type Cents = Cents(value: Int)

export function add(left: Cents, right: Cents): Result<Cents, ArithError> {
  return match left.value + right.value
    | Ok(n) => Ok(Cents(value: n))
    | Err(e) => Err(e)
}

function f(a: Cents, b: Cents): Result<Cents, ArithError> {
  return a + b
}
"#,
    );
}

#[test]
fn arith_user_type_without_add_errors() {
    let src = r#"
export type Cents = Cents(value: Int)

function f(a: Cents, b: Cents): Result<Cents, ArithError> {
  return a + b
}
"#;
    let text = diag_text(src);
    assert!(
        text.contains("no `add` overload") || has_code(src, Code::E0401),
        "text:\n{text}"
    );
}

#[test]
fn arith_same_name_types_are_distinct_by_module() {
    // Language Int still has +; a user type also named Int is a different identity
    // and does not get language Int arithmetic unless its home exports add.
    let src = r#"
export type Int = Int(raw: String)

function f(a: Int, b: Int): Result<Int, ArithError> {
  return a + b
}
"#;
    let text = diag_text(src);
    assert!(
        text.contains("no `add` overload") || has_code(src, Code::E0401),
        "user Int must not use language Int add; text:\n{text}"
    );
}

#[test]
fn arith_overload_two_signatures_same_module() {
    check_ok(
        r#"
export type Money = Money(cents: Int)

export function add(left: Money, right: Money): Result<Money, ArithError> {
  discard right
  return Ok(left)
}

export function add(left: Money, right: Int): Result<Money, ArithError> {
  discard right
  return Ok(left)
}

function f(m: Money, n: Int): Result<Money, ArithError> {
  return m + n
}

function g(a: Money, b: Money): Result<Money, ArithError> {
  return a + b
}
"#,
    );
}

// ── Templates (E0820) ─────────────────────────────────────────────────

#[test]
fn e0820_template_hole_user_type_without_to_string() {
    let src = r#"
type User = User(name: String)

function f(u: User): String { return `hello ${u}` }
"#;
    assert!(has_code(src, Code::E0820), "text:\n{}", diag_text(src));
}

#[test]
fn template_user_type_with_to_string_ok() {
    check_ok(
        r#"
export type User = User(name: String)

export function toString(of: User): String {
  return of.name
}

function f(u: User): String { return `hello ${u}` }
"#,
    );
}

#[test]
fn template_to_string_set_ok() {
    check_ok(
        r#"
function f(unused: Int): String {
  discard unused
  let n = 1
  let b = true
  let s = "x"
  let fl = 1.5
  return `${s} ${n} ${fl} ${b}`
}
"#,
    );
}

#[test]
fn custom_template_tag_ok() {
    check_ok(
        r#"
function sql(parts: List<String>, holes: List<String>): String {
  discard parts
  discard holes
  return "query"
}

function f(unused: Int): String {
  discard unused
  return sql`select ${"x"}`
}
"#,
    );
}

// ── main shapes (E0830) ───────────────────────────────────────────────

#[test]
fn e0830_main_wrong_return() {
    // Async main must return Task, not a bare payload.
    let src = r#"
export async function main(): Int { return 0 }
"#;
    let cs = codes(src);
    assert!(
        cs.contains(&Code::E0830) || cs.contains(&Code::E0841),
        "expected E0830 (or body E0841) for async main without Task, got: {cs:?}"
    );
}

#[test]
fn e0830_main_with_params() {
    let src = r#"
export function main(x: Int): Int { return 0 }
"#;
    assert!(has_code(src, Code::E0830), "codes: {:?}", codes(src));
}

#[test]
fn main_int_ok() {
    check_ok(
        r#"
export function main(): Int { return 0 }
"#,
    );
}

#[test]
fn main_result_ok() {
    check_ok(
        r#"type Fail = | Fail

export function main(): Result<Int, Fail> { return Ok(0) }
"#,
    );
}

#[test]
fn main_task_ok() {
    check_ok(
        r#"type Fail = | Fail

export async function main(): Task<Int, Fail> { return Ok(0) }
"#,
    );
}

// ── try / return / async / await (E0840 / E0841) ──────────────────────

#[test]
fn e0840_try_outside_result_function() {
    let src = r#"type Fail = | Fail

function f(unused: Int): Int {
  discard unused
  let r: Result<Int, Fail> = Ok(1)
  return try r
}
"#;
    assert!(has_code(src, Code::E0840), "text:\n{}", diag_text(src));
}

#[test]
fn e0840_try_inside_lambda() {
    let src = r#"type Fail = | Fail

function f(unused: Int): Result<Int, Fail> {
  discard unused
  let g = () => {
    let r: Result<Int, Fail> = Ok(1)
    try r
  }
  return Ok(g())
}
"#;
    assert!(has_code(src, Code::E0840), "text:\n{}", diag_text(src));
}

#[test]
fn try_in_result_function_ok() {
    check_ok(
        r#"type Fail = | Fail

function f(unused: Int): Result<Int, Fail> {
  discard unused
  let r: Result<Int, Fail> = Ok(1)
  return Ok(try r)
}
"#,
    );
}

#[test]
fn e0841_return_type_mismatch() {
    let src = r#"
function f(unused: Int): Int {
  discard unused
  return "no"
}
"#;
    assert!(has_code(src, Code::E0841), "text:\n{}", diag_text(src));
}

#[test]
fn e0841_return_inside_lambda() {
    let src = r#"
function f(unused: Int): Int {
  discard unused
  let g = () => { return 1 }
  return g()
}
"#;
    assert!(has_code(src, Code::E0841), "text:\n{}", diag_text(src));
}

#[test]
fn await_outside_async_fails() {
    let src = r#"type Fail = | Fail

async function work(unused: Int): Task<Int, Fail> {
  discard unused
  return Ok(1)
}

function f(unused: Int): Result<Int, Fail> {
  discard unused
  return await work()
}
"#;
    assert!(has_code(src, Code::E0401), "text:\n{}", diag_text(src));
}

#[test]
fn await_in_async_yields_result() {
    check_ok(
        r#"type Fail = | Fail

async function work(unused: Int): Task<Int, Fail> {
  discard unused
  return Ok(1)
}

async function f(unused: Int): Task<Int, Fail> {
  discard unused
  let r = await work(unused: 0)
  return r
}
"#,
    );
}

#[test]
fn async_body_is_result_not_task() {
    check_ok(
        r#"type Fail = | Fail

async function f(unused: Int): Task<Int, Fail> {
  discard unused
  return Ok(1)
}
"#,
    );
}

// ── Fixtures ──────────────────────────────────────────────────────────

#[test]
fn complete_fixtures_typecheck_clean() {
    let root = PathBuf::from(env!("CARGO_MANIFEST_DIR"));
    // Only closed programs / self-contained modules (parse-only snippets excluded).
    let files = [
        "tests/fixtures/spec17.ono",
        "tests/fixtures/spec_12_2_extern.ono",
        "tests/corpus/ok/literals.ono",
        "tests/corpus/ok/parse_lambdas.ono",
        "tests/corpus/ok/parse_extern_empty.ono",
        "tests/corpus/ok/parse_extern.ono",
    ];
    for rel in files {
        let path = root.join(rel);
        let text = std::fs::read_to_string(&path).unwrap_or_else(|e| panic!("{rel}: {e}"));
        let r = check::check_source(rel, &text);
        assert!(
            r.diagnostics().is_empty(),
            "{rel} typecheck errors:\n{}",
            r.diagnostics()
                .iter()
                .map(|d| format!("  {}: {}", d.code.as_str(), d.message))
                .collect::<Vec<_>>()
                .join("\n")
        );
    }
}

#[test]
fn e0411_nullary_function_banned() {
    let src = r#"
function routeOptions(): Int {
  return 204
}
"#;
    assert!(has_code(src, Code::E0411), "codes: {:?}", codes(src));
}

#[test]
fn e0411_main_nullary_ok() {
    check_ok(
        r#"
export function main(): Int { return 0 }
"#,
    );
}


#[test]
fn e0416_scalar_result_error() {
    let src = r#"
function f(unused: Int): Result<Int, String> {
  discard unused
  return Ok(0)
}
"#;
    assert!(has_code(src, Code::E0416), "codes: {:?}", codes(src));
}

#[test]
fn e0416_scalar_task_error() {
    let src = r#"
async function f(unused: Int): Task<Int, String> {
  discard unused
  return Ok(0)
}
"#;
    assert!(has_code(src, Code::E0416), "codes: {:?}", codes(src));
}

#[test]
fn e0416_adt_error_ok() {
    check_ok(
        r#"
type Fail = | Fail
function f(unused: Int): Result<Int, Fail> {
  discard unused
  return Ok(0)
}
"#,
    );
}
