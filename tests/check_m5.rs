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
  match x {
    true => return 1,
    false => return 0,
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
  match x {
    None => return 0,
    Some(n) => return n,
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

function f(p: Plan): Done {
  match p {
    Free => return done(),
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
  match p {
    Free => return 0,
    Pro(seats) => return seats,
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
  match x {
    0 => return 0,
    _ => return 1,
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
  match xs {
    [] => return 0,
    [x, ...rest] => return x,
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

// ── Equality comparability (E0810) ────────────────────────────────────

#[test]
fn e0810_function_field_not_comparable() {
    let src = r#"
function f(): Bool {
  let handlers = { onClick: (x: Int) => done() }
  return handlers == handlers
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
    let src = r#"
async function work(): Task<Int, String> { return Ok(1) }

function f(): Bool { return work() == work() }
"#;
    assert!(has_code(src, Code::E0810), "text:\n{}", diag_text(src));
}

#[test]
fn comparable_int_ok() {
    check_ok(
        r#"
function f(): Bool { return 1 == 2 }
"#,
    );
}

// ── Dict/Set keys (E0811) ─────────────────────────────────────────────

#[test]
fn e0811_dict_float_key() {
    let src = r#"
function f(d: Dict<Float, Int>): Int { return 0 }
"#;
    assert!(has_code(src, Code::E0811), "codes: {:?}", codes(src));
}

#[test]
fn e0811_set_float_element() {
    let src = r#"
function f(s: Set<Float>): Int { return 0 }
"#;
    assert!(has_code(src, Code::E0811), "codes: {:?}", codes(src));
}

#[test]
fn dict_string_key_ok() {
    check_ok(
        r#"
function f(d: Dict<String, Int>): Int { return 0 }
"#,
    );
}

#[test]
fn abstract_int_key_ok() {
    check_ok(
        r#"
type UserId = Int

function f(d: Dict<UserId, String>): Int { return 0 }
"#,
    );
}

// ── Templates (E0820) ─────────────────────────────────────────────────

#[test]
fn e0820_template_hole_user_type() {
    let src = r#"
type User = User(name: String)

function f(u: User): String { return `hello ${u}` }
"#;
    assert!(has_code(src, Code::E0820), "text:\n{}", diag_text(src));
}

#[test]
fn template_display_set_ok() {
    check_ok(
        r#"
function f(): String {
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
  return "query"
}

function f(): String { return sql`select ${"x"}` }
"#,
    );
}

// ── main shapes (E0830) ───────────────────────────────────────────────

#[test]
fn e0830_main_wrong_return() {
    let src = r#"
export function main(): Int { return 0 }
"#;
    assert!(has_code(src, Code::E0830), "codes: {:?}", codes(src));
}

#[test]
fn e0830_main_with_params() {
    let src = r#"
export function main(x: Int): Done { return done() }
"#;
    assert!(has_code(src, Code::E0830), "codes: {:?}", codes(src));
}

#[test]
fn main_done_ok() {
    check_ok(
        r#"
import "ono:done"
export function main(): Done { return done() }
"#,
    );
}

#[test]
fn main_result_ok() {
    check_ok(
        r#"
import "ono:done"
export function main(): Result<Done, String> { return Ok(done()) }
"#,
    );
}

#[test]
fn main_task_ok() {
    check_ok(
        r#"
import "ono:done"
export async function main(): Task<Done, String> { return Ok(done()) }
"#,
    );
}

// ── ? / return / async / await (E0840 / E0841) ────────────────────────

#[test]
fn e0840_question_outside_result_function() {
    let src = r#"
function f(): Int {
  let r: Result<Int, String> = Ok(1)
  return r?
}
"#;
    assert!(has_code(src, Code::E0840), "text:\n{}", diag_text(src));
}

#[test]
fn e0840_question_inside_lambda() {
    let src = r#"
function f(): Result<Int, String> {
  let g = () => {
    let r: Result<Int, String> = Ok(1)
    r?
  }
  return Ok(g())
}
"#;
    assert!(has_code(src, Code::E0840), "text:\n{}", diag_text(src));
}

#[test]
fn question_in_result_function_ok() {
    check_ok(
        r#"
function f(): Result<Int, String> {
  let r: Result<Int, String> = Ok(1)
  return Ok(r?)
}
"#,
    );
}

#[test]
fn e0841_return_type_mismatch() {
    let src = r#"
function f(): Int {
  return "no"
}
"#;
    assert!(has_code(src, Code::E0841), "text:\n{}", diag_text(src));
}

#[test]
fn e0841_return_inside_lambda() {
    let src = r#"
function f(): Int {
  let g = () => { return 1 }
  return g()
}
"#;
    assert!(has_code(src, Code::E0841), "text:\n{}", diag_text(src));
}

#[test]
fn await_outside_async_fails() {
    let src = r#"
async function work(): Task<Int, String> { return Ok(1) }

function f(): Result<Int, String> { return await work() }
"#;
    assert!(has_code(src, Code::E0401), "text:\n{}", diag_text(src));
}

#[test]
fn await_in_async_yields_result() {
    check_ok(
        r#"
async function work(): Task<Int, String> { return Ok(1) }

async function f(): Task<Int, String> {
  let r = await work()
  return r
}
"#,
    );
}

#[test]
fn async_body_is_result_not_task() {
    check_ok(
        r#"
async function f(): Task<Int, String> { return Ok(1) }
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
