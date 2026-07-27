//! M4 type-checker unit cases: E0631, E0632, E0601, labels, operators, abstract
//! types, multi-file import cycles, and call-protocol reorder.

use std::collections::HashMap;
use std::path::PathBuf;

use ono::ast::{
    Arg, Block, BlockItem, Decl, Expr, ExprKind, FunctionDecl, LowerName, Module,
};
use ono::check::{
    self, CallProtocol, CheckFileInput, Type, normalize_call_arg_order, proven_inert,
};
use ono::diag::{Code, FileId, Span};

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

// ── E0631 single-ctor unnamed payload (R-M2-35) ──────────────────────

#[test]
fn e0631_single_ctor_unnamed_payload() {
    let src = "type UserId = UserId(Int)\n";
    assert!(has_code(src, Code::E0631), "codes: {:?}", codes(src));
}

#[test]
fn multi_ctor_payload_is_ok() {
    check_ok(
        r#"
type Opt =
  | None
  | Some(Int)

function f(unused: Int): Opt {
  unused
  return Some(1)
}
"#,
    );
}

// ── E0632 anonymous records: values only ──────────────────────────────

#[test]
fn private_module_let_record_value_ok() {
    // Record values may rest privately; never written as types.
    check_ok(
        r#"
let point = { x: 1, y: 2 }
function getX(unused: Int): Int {
  unused
  return point.x
}
"#,
    );
}

#[test]
fn e0632_record_as_param_type() {
    let src = r#"
function getX(of: { x: Int, y: Int }): Int {
  return of.x
}
"#;
    assert!(has_code(src, Code::E0632), "codes: {:?}", codes(src));
}

#[test]
fn e0632_record_as_return_type() {
    let src = r#"
function origin(unused: Int): { x: Int, y: Int } {
  unused
  return { x: 0, y: 0 }
}
"#;
    assert!(has_code(src, Code::E0632), "codes: {:?}", codes(src));
}

#[test]
fn e0632_record_as_let_annotation() {
    let src = r#"
function f(unused: Int): Int {
  unused
  let p: { x: Int } = { x: 1 }
  return p.x
}
"#;
    assert!(has_code(src, Code::E0632), "codes: {:?}", codes(src));
}

#[test]
fn e0632_record_nested_in_option_type() {
    let src = r#"
function wrap(n: Int): Option<{ n: Int }> {
  return Some({ n: n })
}
"#;
    assert!(has_code(src, Code::E0632), "codes: {:?}", codes(src));
}

#[test]
fn e0632_export_let_record() {
    let src = "export let point = { x: 1, y: 2 }\n";
    assert!(has_code(src, Code::E0632), "codes: {:?}", codes(src));
}

#[test]
fn private_record_used_by_exported_fn_ok() {
    check_ok(
        r#"
let digits = {
  "0": 0,
  "1": 1,
}
export function digitValue(ch: String): Option<Int> {
  return digits[ch]
}
"#,
    );
}

#[test]
fn e0632_list_of_records() {
    let src = r#"
function f(unused: Int): Int {
  unused
  let xs = [{ name: "ana" }]
  return 0
}
"#;
    assert!(has_code(src, Code::E0632), "codes: {:?}", codes(src));
}

#[test]
fn e0632_type_decl_record_field() {
    let src = "type Bad = Bad(nested: { x: Int })\n";
    assert!(has_code(src, Code::E0632), "codes: {:?}", codes(src));
}

#[test]
fn named_shape_type_is_ok() {
    check_ok("type Token = Token(hash: String, expires: Int)\n");
}

#[test]
fn named_shape_replaces_record_type() {
    check_ok(
        r#"
type Point = Point(x: Int, y: Int)
function getX(of: Point): Int {
  return of.x
}
export function origin(unused: Int): Point {
  unused
  return Point(x: 0, y: 0)
}
"#,
    );
}

// ── E0601 / E0311 field access ────────────────────────────────────────

#[test]
fn e0601_unknown_field_on_record() {
    let src = r#"
function f(unused: Int): Int {
  unused
  let p = { x: 1, y: 2 }
  return p.z
}
"#;
    assert!(has_code(src, Code::E0601), "codes: {:?}", codes(src));
}

#[test]
fn e0601_method_style_on_list() {
    let src = r#"
import "ono:list"

function f(xs: List<Int>): List<Int> { return xs.filter(where: (x) => x > 0) }
"#;
    let cs = codes(src);
    assert!(
        cs.contains(&Code::E0601) || cs.contains(&Code::E0311),
        "codes: {cs:?}"
    );
}

#[test]
fn e0311_unknown_receiver_on_lambda() {
    let src = r#"
function f(unused: Int): (Int) => Int {
  unused
  return (u) => u.name
}
"#;
    let cs = codes(src);
    assert!(
        cs.contains(&Code::E0311) || cs.contains(&Code::E0601) || cs.contains(&Code::E0401),
        "codes: {cs:?}"
    );
}

#[test]
fn known_receiver_via_list_filter() {
    check_ok(
        r#"
import "ono:list"
import { Keep, Drop } from "ono:core"

type Row = Row(name: String, active: Bool)

function activeNames(of: List<Row>): List<String> {
  return of
    |> list.filter(where: (u) => if (u.active) { produce Keep } else { produce Drop })
    |> list.map(transform: (u) => u.name)
}
"#,
    );
}

// ── labels E071x ──────────────────────────────────────────────────────

#[test]
fn e0711_unlabeled_arg_to_declared_function() {
    let src = r#"
function greet(name: String): String { return name }

function f(unused: Int): String {
  unused
  return greet("hi")
}
"#;
    assert!(has_code(src, Code::E0711), "codes: {:?}", codes(src));
}

#[test]
fn e0712_missing_label() {
    let src = r#"
function add(left: Int, right: Int): Int { return left + right }

function f(unused: Int): Int {
  unused
  return add(left: 1)
}
"#;
    assert!(has_code(src, Code::E0712), "codes: {:?}", codes(src));
}

#[test]
fn e0713_extra_label() {
    let src = r#"
function add(left: Int, right: Int): Int { return left + right }

function f(unused: Int): Int {
  unused
  return add(left: 1, right: 2, extra: 3)
}
"#;
    assert!(has_code(src, Code::E0713), "codes: {:?}", codes(src));
}

#[test]
fn e0714_duplicate_label() {
    let src = r#"
function add(left: Int, right: Int): Int { return left + right }

function f(unused: Int): Int {
  unused
  return add(left: 1, left: 2)
}
"#;
    assert!(has_code(src, Code::E0714), "codes: {:?}", codes(src));
}

#[test]
fn punning_and_labels_ok() {
    check_ok(
        r#"
function add(left: Int, right: Int): Result<Int, ArithError> { return left + right }

function f(unused: Int): Result<Int, ArithError> {
  unused
  let left = 1
  let right = 2
  return add(left, right)
}
"#,
    );
}

// ── operators ─────────────────────────────────────────────────────────

#[test]
fn operators_int_and_bool() {
    check_ok(
        r#"
function f(unused: Int): Result<Int, ArithError> {
  unused
  let a = try 1 + try 2 * 3
  let b = a > 0 && true
  return if (!b || false) { produce Ok(1) } else { produce Ok(0) }
}
"#,
    );
}

#[test]
fn operator_type_error_int_plus_string() {
    let src = r#"
function f(unused: Int): Int {
  unused
  return 1 + "x"
}
"#;
    let cs = codes(src);
    assert!(
        cs.contains(&Code::E0401) || cs.contains(&Code::E0402),
        "codes: {cs:?}"
    );
}

// ── type holders (ADT) vs banned equations ────────────────────────────

#[test]
fn type_holder_adt_ok() {
    check_ok(
        r#"
type UserId = UserId(val: Int)

function parse(n: Int): UserId { return UserId(val: n) }

function toInt(id: UserId): Int { return id.val }
"#,
    );
}

#[test]
fn e0633_type_equation_to_int_rejected() {
    let src = r#"
type UserId = Int
function f(unused: Int): Int {
  unused
  return 0
}
"#;
    assert!(has_code(src, Code::E0633), "codes: {:?}", codes(src));
}

#[test]
fn self_brand_abstract_ok() {
    check_ok(
        r#"
export type Handle = Handle
function id(h: Handle): Handle { return h }
"#,
    );
}

// ── unbound ───────────────────────────────────────────────────────────

#[test]
fn e0300_unbound_value() {
    let src = r#"
function f(unused: Int): Int {
  unused
  return missing
}
"#;
    assert!(has_code(src, Code::E0300), "codes: {:?}", codes(src));
}

// ── shape fields ──────────────────────────────────────────────────────

#[test]
fn single_ctor_shape_field_access() {
    check_ok(
        r#"
type User = User(name: String, active: Bool)

function nameOf(u: User): String { return u.name }
"#,
    );
}

// ── ProvenInert + reorder ─────────────────────────────────────────────

#[test]
fn proven_inert_literals_and_calls() {
    let span = Span {
        file: FileId(0),
        start: 0,
        end: 1,
    };
    let lit = Expr {
        span,
        kind: ExprKind::Int(1),
    };
    assert!(proven_inert(&lit));
    let call = Expr {
        span,
        kind: ExprKind::Call {
            callee: Box::new(Expr {
                span,
                kind: ExprKind::Var("f".into()),
            }),
            args: vec![],
        },
    };
    assert!(!proven_inert(&call));
}

#[test]
fn normalize_call_arg_order_reorders_labels() {
    let sp = |s, e| Span {
        file: FileId(0),
        start: s,
        end: e,
    };
    let call_span = sp(10, 30);
    let module = Module {
        imports: vec![],
        decls: vec![Decl::Function(FunctionDecl {
            span: sp(0, 50),
            export: false,
            doc: vec![],
            is_async: false,
            name: LowerName {
                name: "g".into(),
                span: sp(0, 1),
            },
            generics: vec![],
            params: vec![],
            return_type: None,
            body: Block {
                span: sp(0, 50),
                items: vec![BlockItem::Expr(Expr {
                    span: call_span,
                    kind: ExprKind::Call {
                        callee: Box::new(Expr {
                            span: sp(10, 11),
                            kind: ExprKind::Var("f".into()),
                        }),
                        args: vec![
                            Arg::Labeled {
                                label: LowerName {
                                    name: "b".into(),
                                    span: sp(12, 13),
                                },
                                value: Expr {
                                    span: sp(14, 15),
                                    kind: ExprKind::Int(2),
                                },
                            },
                            Arg::Labeled {
                                label: LowerName {
                                    name: "a".into(),
                                    span: sp(16, 17),
                                },
                                value: Expr {
                                    span: sp(18, 19),
                                    kind: ExprKind::Int(1),
                                },
                            },
                        ],
                    },
                })],
            },
        })],
    };
    let mut protocols = HashMap::new();
    protocols.insert(
        call_span.start,
        CallProtocol::new(
            vec!["a".into(), "b".into()],
            vec![Type::Int, Type::Int],
            Type::Bool,
            true,
        ),
    );
    let (rewritten, warnings) = normalize_call_arg_order(&module, &protocols);
    assert!(warnings.is_empty());
    let Decl::Function(f) = &rewritten.decls[0] else {
        panic!("expected function");
    };
    let BlockItem::Expr(e) = &f.body.items[0] else {
        panic!("expected expr");
    };
    let ExprKind::Call { args, .. } = &e.kind else {
        panic!("expected call");
    };
    match &args[0] {
        Arg::Labeled { label, .. } => assert_eq!(label.name, "a"),
        other => panic!("expected labeled a first, got {other:?}"),
    }
    match &args[1] {
        Arg::Labeled { label, .. } => assert_eq!(label.name, "b"),
        other => panic!("expected labeled b second, got {other:?}"),
    }
}

// ── multi-file import cycle (E0501) ───────────────────────────────────

#[test]
fn multi_file_import_cycle_is_e0501() {
    let dir = PathBuf::from(env!("CARGO_TARGET_TMPDIR"))
        .join(format!("ono_cycle_{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let a = dir.join("a.ono");
    let b = dir.join("b.ono");
    std::fs::write(&a, "import \"file:./b.ono\"\nlet x = 1\n").unwrap();
    std::fs::write(&b, "import \"file:./a.ono\"\nlet y = 2\n").unwrap();

    let inputs = vec![
        CheckFileInput {
            path: a.clone(),
            display_name: a.as_os_str().to_os_string(),
            text: std::fs::read_to_string(&a).unwrap(),
            file_id: FileId(0),
        },
        CheckFileInput {
            path: b.clone(),
            display_name: b.as_os_str().to_os_string(),
            text: std::fs::read_to_string(&b).unwrap(),
            file_id: FileId(1),
        },
    ];
    let r = check::check_files(inputs);
    let cs: Vec<Code> = r.diagnostics().iter().map(|d| d.code).collect();
    assert!(
        cs.contains(&Code::E0501),
        "expected E0501 cycle, got: {:?}",
        r.diagnostics()
            .iter()
            .map(|d| format!("{}: {}", d.code.as_str(), d.message))
            .collect::<Vec<_>>()
    );
    let _ = std::fs::remove_dir_all(&dir);
}

// ── simple happy path ─────────────────────────────────────────────────

#[test]
fn simple_module_let_int_ok() {
    check_ok("export let x = 1\n");
}

#[test]
fn call_protocol_recorded_for_declared_call() {
    let r = check::check_source(
        "t.ono",
        r#"
function add(left: Int, right: Int): Result<Int, ArithError> { return left + right }

function f(unused: Int): Result<Int, ArithError> {
  unused
  return add(right: 2, left: 1)
}
"#,
    );
    assert!(
        r.diagnostics().is_empty(),
        "{:?}",
        r.diagnostics()
            .iter()
            .map(|d| &d.message)
            .collect::<Vec<_>>()
    );
    assert!(
        !r.protocols().is_empty(),
        "expected at least one call protocol"
    );
}

// ── real fixtures (complete programs) ─────────────────────────────────

/// Spec §17 and self-contained corpus modules must typecheck clean under M4.
/// Incomplete *snippet* fixtures (unbound free vars) correctly fail — they are
/// parse/format fixtures, not closed programs.
#[test]
fn complete_fixtures_typecheck_clean() {
    let root = PathBuf::from(env!("CARGO_MANIFEST_DIR"));
    let files = [
        "tests/fixtures/spec17.ono",
        "tests/fixtures/spec_12_1_read_user.ono",
        "tests/fixtures/spec_12_2_extern.ono",
        "tests/corpus/ok/literals.ono",
        "tests/corpus/ok/parse_lambdas.ono",
        "tests/corpus/ok/parse_extern_empty.ono",
        "tests/corpus/ok/parse_extern.ono",
        "tests/corpus/ok/parse_empty_record_pattern.ono",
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
fn e0631_negative_from_r_m2_35() {
    // PLAN M4 owes this negative (R-M2-35).
    assert!(has_code("type Token = Token(String)\n", Code::E0631));
}

// ── §4.3 String + String concatenation ───────────────────────────────

#[test]
fn string_plus_string_is_string() {
    check_ok(
        r#"
function greet(name: String): String { return "hello " + name + "!" }
"#,
    );
}

#[test]
fn string_plus_int_is_error() {
    let src = r#"
function bad(unused: Int): String {
  unused
  return "n=" + 1
}
"#;
    assert!(has_code(src, Code::E0401), "codes: {:?}", codes(src));
}

#[test]
fn string_minus_string_is_error() {
    let src = r#"
function bad(unused: Int): String {
  unused
  return "a" - "b"
}
"#;
    assert!(has_code(src, Code::E0401), "codes: {:?}", codes(src));
}

#[test]
fn int_plus_int_still_works() {
    check_ok(
        r#"
function add(a: Int, b: Int): Result<Int, ArithError> { return a + b }
"#,
    );
}

// ── R-IF-TOTAL-VALUE ─────────────────────────────────────────────────

#[test]
fn incomplete_if_as_let_value_is_error() {
    let src = r#"
function f(x: Int): Int {
  let y = if (x < 0) {
    produce 0
  }
  return y
}
"#;
    assert!(
        has_code(src, Code::E0401),
        "incomplete if bound to let must error, codes: {:?}\n{:?}",
        codes(src),
        check::check_source("test.ono", src)
            .diagnostics()
            .iter()
            .map(|d| &d.message)
            .collect::<Vec<_>>()
    );
}

#[test]
fn incomplete_if_as_return_operand_is_error() {
    let src = r#"
function f(x: Int): Int {
  return if (x < 0) {
    produce 0
  }
}
"#;
    assert!(
        has_code(src, Code::E0401),
        "incomplete if under return must error, codes: {:?}",
        codes(src)
    );
}

#[test]
fn incomplete_else_if_chain_as_value_is_error() {
    let src = r#"
function f(x: Int): Int {
  let y = if (x < 0) {
    produce 0
  } else if (x == 0) {
    produce 1
  }
  return y
}
"#;
    assert!(
        has_code(src, Code::E0401),
        "else-if without final else as value must error, codes: {:?}",
        codes(src)
    );
}

#[test]
fn total_if_as_let_value_is_ok() {
    check_ok(
        r#"
function f(x: Int): Int {
  let y = if (x < 0) {
    produce 0
  } else {
    produce x
  }
  return y
}
"#,
    );
}

#[test]
fn statement_early_exit_if_is_ok() {
    check_ok(
        r#"
function f(x: Int): Int {
  if (x < 0) {
    return 0
  }
  return x
}

function g(x: Option<Int>): Option<Int> {
  return match x {
    None => None,
    Some(n) => {
      if (n > 8) {
        produce None
      }
      produce Some(n)
    },
  }
}
"#,
    );
}

// ── R-PRODUCE B1 — statement-if transparent produce frames ───────────

#[test]
fn statement_if_produce_unifies_with_outer_arm() {
    // Nested produce frames used to accept `produce "no"` here (then-block
    // typed in isolation). B1: produce targets the arm — must be Option<Int>.
    let src = r#"
function bad(x: Int): Int {
  return match x {
    n => {
      if (n < 0) {
        produce "no"
      }
      produce n
    },
  }
}
"#;
    let checked = check::check_source("test.ono", src);
    let diags = checked.diagnostics();
    assert!(
        !diags.is_empty(),
        "produce String in Int arm must error (B1), got ok"
    );
    let msg = diags
        .iter()
        .map(|d| d.message.as_str())
        .collect::<Vec<_>>()
        .join("\n");
    assert!(
        msg.contains("produce") || msg.contains("String") || msg.contains("Int"),
        "expected produce/type mismatch, got: {msg}"
    );
}

#[test]
fn statement_if_produce_siblings_same_arm_type_ok() {
    check_ok(
        r#"
function g(x: Int): Option<Int> {
  return match x {
    n if n > 8 => None,
    n => {
      if (n < 0) {
        if (n < -10) {
          produce None
        }
        produce None
      }
      produce Some(n)
    },
  }
}
"#,
    );
}

#[test]
fn value_if_arms_still_own_produce_frames() {
    check_ok(
        r#"
function f(x: Int): Int {
  let y = if (x < 0) {
    produce 0
  } else {
    produce x
  }
  return y
}
"#,
    );
}

#[test]
fn produce_in_function_body_statement_if_is_error() {
    // Function body is not a value region; statement-if is transparent →
    // produce has no frame. Use `return`.
    let src = r#"
function f(x: Int): Int {
  if (x < 0) {
    produce 0
  }
  return x
}
"#;
    assert!(
        has_code(src, Code::E0412),
        "produce in function-level statement-if must be E0412, codes: {:?}",
        codes(src)
    );
}

// ── Path coverage (Never ≠ always-exits) ─────────────────────────────

#[test]
fn function_incomplete_if_return_is_error() {
    let src = r#"
function f(x: Int): Int {
  if (x < 0) {
    return 0
  }
}
"#;
    assert!(
        has_code(src, Code::E0841),
        "incomplete last if must not count as full coverage, codes: {:?}",
        codes(src)
    );
}

#[test]
fn match_arm_incomplete_if_produce_is_error() {
    let src = r#"
function g(x: Int): Int {
  return match x {
    n => {
      if (n < 0) {
        produce 0
      }
    },
  }
}
"#;
    assert!(
        has_code(src, Code::E0412),
        "incomplete produce paths in arm must error, codes: {:?}",
        codes(src)
    );
}

#[test]
fn value_block_incomplete_if_produce_is_error() {
    let src = r#"
function h(x: Int): Int {
  let y = {
    if (x < 0) {
      produce 0
    }
  }
  return y
}
"#;
    assert!(
        has_code(src, Code::E0412),
        "incomplete value block must error, codes: {:?}",
        codes(src)
    );
}

#[test]
fn value_if_arm_incomplete_inner_if_is_error() {
    let src = r#"
function f(x: Int): Int {
  let y = if (x < 0) {
    produce 0
  } else {
    if (x == 0) {
      produce 1
    }
  }
  return y
}
"#;
    assert!(
        has_code(src, Code::E0412),
        "value-if else arm incomplete path must error, codes: {:?}",
        codes(src)
    );
}

#[test]
fn early_exit_then_final_return_still_ok() {
    check_ok(
        r#"
function f(x: Int): Int {
  if (x < 0) {
    return 0
  }
  return x
}

function g(x: Int): Int {
  return match x {
    n if n < 0 => 0,
    n => n,
  }
}
"#,
    );
}

// ── R-RETURN-VALUE-REGION ────────────────────────────────────────────

#[test]
fn return_in_value_if_arm_is_error() {
    let src = r#"
function f(x: Int): Int {
  let y = if (x < 0) {
    return 0
  } else {
    produce 1
  }
  return 999
}
"#;
    assert!(
        has_code(src, Code::E0841),
        "return in value-if must be E0841, codes: {:?}",
        codes(src)
    );
}

#[test]
fn return_in_standalone_value_block_is_error() {
    let src = r#"
function f(x: Int): Int {
  let y = {
    if (x < 0) {
      return 0
    }
    produce 1
  }
  return 999
}
"#;
    assert!(
        has_code(src, Code::E0841),
        "return in value block must be E0841, codes: {:?}",
        codes(src)
    );
}

#[test]
fn return_in_function_body_statement_if_still_ok() {
    check_ok(
        r#"
function f(x: Int): Int {
  if (x < 0) {
    return 0
  }
  return x
}
"#,
    );
}

#[test]
fn value_if_with_produce_both_arms_ok() {
    check_ok(
        r#"
function f(x: Int): Result<Int, ArithError> {
  let y = if (x < 0) {
    produce 0
  } else {
    produce 1
  }
  return y + 100
}
"#,
    );
}

// ── R-VOID ─────────────────────────────────────────────────────────────

#[test]
fn void_result_gate_and_question() {
    check_ok(
        r#"
type E = Bad(message: String)

function gate(x: Int): Result<void, E> {
  if (x < 0) {
    return Err(Bad(message: "neg\n"))
  }
  return Ok(void)
}

function useGate(x: Int): Result<Int, E> {
  try gate(x)
  return Ok(x)
}
"#,
    );
}

#[test]
fn void_as_let_and_match() {
    check_ok(
        r#"
function f(x: Int): void {
  let v: void = void
  return match x
    | 0 => void
    | _ => v
}
"#,
    );
}

#[test]
fn void_not_unifiable_with_int() {
    let src = r#"
function f(x: Int): Int {
  return void
}
"#;
    assert!(
        !codes(src).is_empty(),
        "expected type error for return void as Int"
    );
}

#[test]
fn self_equation_abstract_is_opaque_brand() {
    // `type T = T` is a legal opaque brand (lib/std/ono/json.ono `JsonValue`).
    check_ok(
        r#"
export type JsonValue = JsonValue
function f(x: JsonValue): JsonValue {
  return x
}
"#,
    );
}

// ── Result arithmetic (R-ARITH-RESULT) ────────────────────────────────

#[test]
fn div_by_literal_zero_is_e0413() {
    // Proven-zero divisor is E0413 (R-FLOW-REFINE); unknown stays Result.
    let cs = codes(
        r#"
function f(unused: Int): Result<Int, ArithError> {
  unused
  return 12 / 0
}
"#,
    );
    assert!(cs.contains(&Code::E0413), "codes: {cs:?}");
}

#[test]
fn div_by_unknown_var_is_ok_result() {
    check_ok(
        r#"
function f(b: Int): Result<Int, ArithError> {
  return 12 / b
}
"#,
    );
}

#[test]
fn rem_by_literal_zero_is_e0413() {
    let cs = codes(
        r#"
function f(unused: Int): Result<Int, ArithError> {
  unused
  return 12 % 0
}
"#,
    );
    assert!(cs.contains(&Code::E0413), "codes: {cs:?}");
}

#[test]
fn div_in_zero_branch_is_e0413() {
    let cs = codes(
        r#"
function f(a: Int, b: Int): Result<Int, ArithError> {
  return if (b == 0) {
    produce a / b
  } else {
    produce Ok(0)
  }
}
"#,
    );
    assert!(cs.contains(&Code::E0413), "codes: {cs:?}");
}

#[test]
fn div_by_nonzero_literal_ok() {
    check_ok(
        r#"
function f(unused: Int): Result<Int, ArithError> {
  unused
  return 12 / 3
}
"#,
    );
}

#[test]
fn div_after_ne_zero_and_else_ok() {
    check_ok(
        r#"
function f(a: Int, b: Int): Result<Int, ArithError> {
  return if (b != 0) {
    produce a / b
  } else {
    produce Ok(0)
  }
}
"#,
    );
}

#[test]
fn float_div_by_literal_zero_is_e0413() {
    let cs = codes(
        r#"
function f(unused: Int): Result<Float, ArithError> {
  unused
  return 1.0 / 0.0
}
"#,
    );
    assert!(cs.contains(&Code::E0413), "codes: {cs:?}");
}

#[test]
fn float_div_by_unknown_is_ok_result() {
    check_ok(
        r#"
function f(d: Float): Result<Float, ArithError> {
  return 1.0 / d
}
"#,
    );
}

#[test]
fn float_div_after_ne_zero_ok() {
    check_ok(
        r#"
function f(a: Float, d: Float): Result<Float, ArithError> {
  if (d != 0.0) {
    return a / d
  }
  return Ok(0.0)
}
"#,
    );
}

#[test]
fn float_div_nonzero_literal_ok() {
    check_ok(
        r#"
function f(unused: Int): Result<Float, ArithError> {
  unused
  return 12.0 / 3.0
}
"#,
    );
}

// ── fixed-width arithmetic keeps width; mix uses lub (R-ARITH-RESULT) ─

#[test]
fn u8_add_yields_result_u8() {
    check_ok(
        r#"
function f(unused: Int): Result<U8, ArithError> {
  unused
  let a: U8 = 200
  let b: U8 = 100
  return a + b
}
"#,
    );
}

#[test]
fn u8_div_by_nonzero_literal_ok() {
    check_ok(
        r#"
function f(unused: Int): Result<Int, ArithError> {
  unused
  let a: U8 = 12
  return a / 3
}
"#,
    );
}

#[test]
fn u8_div_by_u8_is_ok_result() {
    check_ok(
        r#"
function f(a: U8, b: U8): Result<U8, ArithError> {
  return a / b
}
"#,
    );
}

#[test]
fn u8_div_after_ne_zero_ok() {
    check_ok(
        r#"
function f(a: U8, b: U8): Result<U8, ArithError> {
  if (b != 0) {
    return a / b
  }
  let z: U8 = 0
  return Ok(z)
}
"#,
    );
}

#[test]
fn u8_plus_int_yields_result_int() {
    check_ok(
        r#"
function f(a: U8, n: Int): Result<Int, ArithError> {
  return a + n
}
"#,
    );
}

#[test]
fn u8_plus_int_not_assignable_to_result_u8() {
    // Ok type must be the larger size (Int), not U8.
    let src = r#"
function f(a: U8, n: Int): Result<U8, ArithError> {
  return a + n
}
"#;
    let cs = codes(src);
    assert!(
        cs.contains(&Code::E0401) || cs.contains(&Code::E0841),
        "codes: {cs:?}"
    );
}

#[test]
fn u8_sum_assignable_to_result_u8() {
    check_ok(
        r#"
function f(unused: Int): Result<U8, ArithError> {
  unused
  let a: U8 = 10
  let b: U8 = 20
  return a + b
}
"#,
    );
}

// ── R-FLOW-REFINE: Option / ADT payload narrowing ─────────────────────

#[test]
fn option_if_narrows_to_payload() {
    check_ok(
        r#"
function f(o: Option<Int>): Int {
  if (o) {
    return o
  }
  return 0
}
"#,
    );
}

#[test]
fn option_early_exit_none_narrows_fallthrough() {
    // Residual on_false after early-exit `if` must refine the rest of the block.
    check_ok(
        r#"
function f(o: Option<Int>): Int {
  if (o == None) {
    return 0
  }
  return o
}
"#,
    );
}

#[test]
fn option_early_exit_not_narrows_fallthrough() {
    check_ok(
        r#"
function f(o: Option<Int>): Int {
  if (!o) {
    return 0
  }
  return o
}
"#,
    );
}

#[test]
fn option_else_exits_then_fallthrough_narrows() {
    // Fall-through only from then → residual is on_true (payload).
    check_ok(
        r#"
function f(o: Option<Int>): Int {
  if (o) {
    void
  } else {
    return 0
  }
  return o
}
"#,
    );
}

#[test]
fn chained_early_exit_refines_both() {
    check_ok(
        r#"
function f(a: Option<Int>, b: Option<Int>): List<Int> {
  if (a == None) {
    return []
  }
  if (b == None) {
    return []
  }
  return [a, b]
}
"#,
    );
}

#[test]
fn early_exit_zero_divisor_fallthrough() {
    // After `if (x == 0) { return }`, x is NonZero — `/` is still Result, not E0413.
    check_ok(
        r#"
function f(x: Int): Result<Int, ArithError> {
  if (x == 0) {
    return Err(DivisionByZero)
  }
  return Ok(try 1 / x)
}
"#,
    );
}

#[test]
fn early_exit_const_dead_on_fallthrough() {
    // Residual Const/NotEqual on fall-through enables E0805.
    let cs = codes(
        r#"
function f(x: Int): Int {
  if (x == 5) {
    return 1
  }
  if (x == 5) {
    return 2
  }
  return 0
}
"#,
    );
    assert!(
        cs.contains(&Code::E0805),
        "expected E0805 on fall-through x==5 after early exit, got {cs:?}"
    );
}

#[test]
fn option_if_else_keeps_option() {
    // else branch: o is still Option — cannot return as Int.
    let cs = codes(
        r#"
function f(o: Option<Int>): Int {
  if (o) {
    return 1
  } else {
    return o
  }
}
"#,
    );
    assert!(
        cs.contains(&Code::E0401) || cs.contains(&Code::E0841),
        "codes: {cs:?}"
    );
}

#[test]
fn option_ne_none_narrows() {
    check_ok(
        r#"
function f(o: Option<String>): String {
  if (o != None) {
    return o
  }
  return ""
}
"#,
    );
}

#[test]
fn option_eq_none_else_narrows() {
    check_ok(
        r#"
function f(o: Option<Int>): Int {
  if (o == None) {
    return 0
  } else {
    return o
  }
}
"#,
    );
}

#[test]
fn option_ternary_narrows() {
    check_ok(
        r#"
function f(o: Option<Int>): Int {
  return o ? o : 0
}
"#,
    );
}

#[test]
fn option_not_swaps_narrowing() {
    check_ok(
        r#"
function f(o: Option<Int>): Int {
  if (!o) {
    return 0
  } else {
    return o
  }
}
"#,
    );
}

#[test]
fn match_some_narrows_scrutinee() {
    check_ok(
        r#"
function f(o: Option<Int>): Int {
  return match o {
    Some(_) => o,
    None => 0,
  }
}
"#,
    );
}

#[test]
fn match_ok_narrows_scrutinee() {
    check_ok(
        r#"
type Fail = Fail
function f(r: Result<Int, Fail>): Int {
  return match r {
    Ok(_) => r,
    Err(_) => 0,
  }
}
"#,
    );
}

#[test]
fn match_err_narrows_scrutinee() {
    check_ok(
        r#"
function f(r: Result<Int, ArithError>): ArithError {
  return match r {
    Ok(_) => DivisionByZero,
    Err(_) => r,
  }
}
"#,
    );
}

#[test]
fn user_adt_payload_match_uses_pattern_bind() {
    // User ADTs do not smart-cast the scrutinee to the payload (only Option/Result).
    check_ok(
        r#"
type Box = Full(Int) | Empty

function f(b: Box): Int {
  return match b {
    Full(n) => n,
    Empty => 0,
  }
}
"#,
    );
}

#[test]
fn option_without_test_stays_option() {
    let cs = codes(
        r#"
function f(o: Option<Int>): Int {
  return o
}
"#,
    );
    assert!(
        cs.contains(&Code::E0401) || cs.contains(&Code::E0841),
        "codes: {cs:?}"
    );
}

// ── R-FLOW-DEAD: always-true / always-false conditions ────────────────

#[test]
fn if_true_is_e0805() {
    let cs = codes(
        r#"
function f(unused: Int): Int {
  unused
  if (true) {
    return 1
  }
  return 0
}
"#,
    );
    assert!(cs.contains(&Code::E0805), "codes: {cs:?}");
}

#[test]
fn if_false_is_e0805() {
    let cs = codes(
        r#"
function f(unused: Int): Int {
  unused
  if (false) {
    return 1
  }
  return 0
}
"#,
    );
    assert!(cs.contains(&Code::E0805), "codes: {cs:?}");
}

#[test]
fn let_false_eq_true_is_e0805() {
    let cs = codes(
        r#"
function f(unused: Int): Int {
  unused
  let a = false
  if (a == true) {
    return 1
  }
  return 0
}
"#,
    );
    assert!(cs.contains(&Code::E0805), "codes: {cs:?}");
}

#[test]
fn let_false_eq_false_is_e0805() {
    let cs = codes(
        r#"
function f(unused: Int): Int {
  unused
  let a = false
  if (a == false) {
    return 1
  }
  return 0
}
"#,
    );
    assert!(cs.contains(&Code::E0805), "codes: {cs:?}");
}

#[test]
fn path_zero_then_ne_zero_is_e0805() {
    let cs = codes(
        r#"
function f(a: Int, b: Int): Int {
  if (b == 0) {
    if (b != 0) {
      return a
    }
    return 0
  }
  return 1
}
"#,
    );
    assert!(cs.contains(&Code::E0805), "codes: {cs:?}");
}

#[test]
fn bool_param_if_not_constant() {
    // Parameters are not const — legal either way.
    check_ok(
        r#"
function f(a: Bool): Int {
  if (a == true) {
    return 1
  }
  return 0
}
"#,
    );
}

#[test]
fn let_int_eq_same_is_e0805() {
    let cs = codes(
        r#"
function f(unused: Int): Int {
  unused
  let a = 5
  if (a == 5) {
    return 1
  }
  return 0
}
"#,
    );
    assert!(cs.contains(&Code::E0805), "codes: {cs:?}");
}

#[test]
fn let_int_eq_other_is_e0805() {
    let cs = codes(
        r#"
function f(unused: Int): Int {
  unused
  let a = 5
  if (a == 6) {
    return 1
  }
  return 0
}
"#,
    );
    assert!(cs.contains(&Code::E0805), "codes: {cs:?}");
}

#[test]
fn let_string_eq_is_e0805() {
    let cs = codes(
        r#"
function f(unused: Int): Int {
  unused
  let s = "hi"
  if (s == "hi") {
    return 1
  }
  return 0
}
"#,
    );
    assert!(cs.contains(&Code::E0805), "codes: {cs:?}");
}

#[test]
fn let_none_if_is_e0805() {
    let cs = codes(
        r#"
function f(unused: Int): Int {
  unused
  let o: Option<Int> = None
  if (o) {
    return 1
  }
  return 0
}
"#,
    );
    assert!(cs.contains(&Code::E0805), "codes: {cs:?}");
}

#[test]
fn let_some_ne_none_is_e0805() {
    let cs = codes(
        r#"
function f(unused: Int): Int {
  unused
  let o = Some(1)
  if (o != None) {
    return 1
  }
  return 0
}
"#,
    );
    assert!(cs.contains(&Code::E0805), "codes: {cs:?}");
}

#[test]
fn int_param_eq_not_constant() {
    check_ok(
        r#"
function f(a: Int): Int {
  if (a == 5) {
    return 1
  }
  return 0
}
"#,
    );
}

#[test]
fn path_eq_five_then_eq_six_is_e0805() {
    let cs = codes(
        r#"
function f(a: Int): Int {
  if (a == 5) {
    if (a == 6) {
      return 1
    }
    return 2
  }
  return 0
}
"#,
    );
    assert!(cs.contains(&Code::E0805), "codes: {cs:?}");
}

#[test]
fn field_path_const_is_e0805() {
    let cs = codes(
        r#"
function f(unused: Int): Int {
  unused
  let r = { x: 5 }
  if (r.x == 5) {
    return 1
  }
  return 0
}
"#,
    );
    assert!(cs.contains(&Code::E0805), "codes: {cs:?}");
}

#[test]
fn field_path_narrow_from_param() {
    // nested always-false on shape field path
    let cs = codes(
        r#"
type Rec = Rec(x: Int)
function f(r: Rec): Int {
  if (r.x == 5) {
    if (r.x == 6) {
      return 1
    }
    return 2
  }
  return 0
}
"#,
    );
    assert!(cs.contains(&Code::E0805), "codes: {cs:?}");
}

#[test]
fn ne_then_eq_is_e0805() {
    let cs = codes(
        r#"
function f(a: Int): Int {
  if (a != 5) {
    if (a == 5) {
      return 1
    }
    return 2
  }
  return 0
}
"#,
    );
    assert!(cs.contains(&Code::E0805), "codes: {cs:?}");
}

#[test]
fn relational_const_is_e0805() {
    let cs = codes(
        r#"
function f(unused: Int): Int {
  unused
  let a = 3
  if (a < 5) {
    return 1
  }
  return 0
}
"#,
    );
    assert!(cs.contains(&Code::E0805), "codes: {cs:?}");
}

#[test]
fn arith_let_const_is_e0805() {
    let cs = codes(
        r#"
function f(unused: Int): Int {
  unused
  let a = 2 + 3
  if (a == 5) {
    return 1
  }
  return 0
}
"#,
    );
    assert!(cs.contains(&Code::E0805), "codes: {cs:?}");
}

#[test]
fn and_short_circuit_false_facts() {
    // if (true && a == 5) then a is 5
    let cs = codes(
        r#"
function f(a: Int): Int {
  if (true && a == 5) {
    if (a == 6) {
      return 1
    }
    return 2
  }
  return 0
}
"#,
    );
    assert!(cs.contains(&Code::E0805), "codes: {cs:?}");
}

#[test]
fn match_const_scrutinee_impossible_arm() {
    let cs = codes(
        r#"
function f(unused: Int): Int {
  unused
  let b = true
  return match b {
    true => 1,
    false => 0,
  }
}
"#,
    );
    assert!(
        cs.contains(&Code::E0806),
        "expected impossible false arm E0806, codes: {cs:?}"
    );
    assert!(
        !cs.contains(&Code::E0802),
        "const-scrutinee dead arm is E0806, not E0802: {cs:?}"
    );
}

#[test]
fn match_const_scrutinee_pattern_bind() {
    // Some(5): n is const 5 → if (n == 5) is E0805; None arm impossible → E0806
    let cs = codes(
        r#"
function f(unused: Int): Int {
  unused
  let o = Some(5)
  return match o {
    Some(n) => if (n == 5) { produce 1 } else { produce 0 },
    None => 0,
  }
}
"#,
    );
    assert!(cs.contains(&Code::E0805), "codes: {cs:?}");
    assert!(cs.contains(&Code::E0806), "codes: {cs:?}");
}

#[test]
fn dict_string_index_const_is_e0805() {
    let cs = codes(
        r#"
function f(unused: Int): Int {
  unused
  let d: Dict<String, Int> = { "a": 1 }
  if (d["a"] == 1) {
    return 1
  }
  return 0
}
"#,
    );
    assert!(cs.contains(&Code::E0805), "codes: {cs:?}");
}

#[test]
fn u8_const_eq_int_literal_is_e0805() {
    let cs = codes(
        r#"
function f(unused: Int): Int {
  unused
  let a: U8 = 5
  if (a == 5) {
    return 1
  }
  return 0
}
"#,
    );
    assert!(cs.contains(&Code::E0805), "codes: {cs:?}");
}

#[test]
fn float_neg_zero_eq_zero_is_e0805() {
    let cs = codes(
        r#"
function f(unused: Int): Int {
  unused
  let a = -0.0
  if (a == 0.0) {
    return 1
  }
  return 0
}
"#,
    );
    assert!(cs.contains(&Code::E0805), "codes: {cs:?}");
}

#[test]
fn match_guard_dead_condition() {
    let cs = codes(
        r#"
function f(unused: Int): Int {
  unused
  let a = 5
  return match a {
    n if n == 5 => 1,
    _ => 0,
  }
}
"#,
    );
    // guard n == 5 always true after binding from const 5... n is bound to a which is 5
    // pattern Binding n matches any, const bind n=5 from scrut, guard always true
    assert!(cs.contains(&Code::E0805), "codes: {cs:?}");
}

#[test]
fn option_field_if_narrows() {
    check_ok(
        r#"
type Wrap = Wrap(o: Option<Int>)
function f(r: Wrap): Int {
  if (r.o) {
    return r.o
  }
  return 0
}
"#,
    );
}

#[test]
fn dynamic_index_refines_after_index_const() {
    // After i is const 0, xs[i] is the same path as xs[0].
    let cs = codes(
        r#"
function f(unused: Int): Int {
  unused
  let xs = [10, 20]
  let i = 0
  if (xs[i] == 10) {
    return 1
  }
  return 0
}
"#,
    );
    assert!(cs.contains(&Code::E0805), "codes: {cs:?}");
}

#[test]
fn dynamic_index_path_fact_from_param() {
    let cs = codes(
        r#"
function f(xs: List<Int>, i: Int): Int {
  if (i == 0) {
    if (xs[i] == 5) {
      if (xs[i] == 6) {
        return 1
      }
      return 2
    }
    return 3
  }
  return 0
}
"#,
    );
    assert!(cs.contains(&Code::E0805), "codes: {cs:?}");
}

#[test]
fn and_false_meet_keeps_shared_facts() {
    // (a == 0 && b == 0) false does not prove a == 0 alone.
    check_ok(
        r#"
function f(a: Int, b: Int): Int {
  if (a == 0 && b == 0) {
    return 1
  } else {
    if (a == 0) {
      return 2
    }
    return 3
  }
}
"#,
    );
}

#[test]
fn and_true_refines_both() {
    let cs = codes(
        r#"
function f(a: Int, b: Int): Int {
  if (a == 5 && b == 6) {
    if (a == 7) {
      return 1
    }
    return 2
  }
  return 0
}
"#,
    );
    assert!(cs.contains(&Code::E0805), "codes: {cs:?}");
}

#[test]
fn or_false_refines_both_false() {
    let cs = codes(
        r#"
function f(a: Int, b: Int): Int {
  if (a == 0 || b == 0) {
    return 1
  } else {
    if (a == 0) {
      return 2
    }
    return 3
  }
}
"#,
    );
    assert!(cs.contains(&Code::E0805), "codes: {cs:?}");
}

#[test]
fn custom_tobool_presence_narrows() {
    check_ok(
        r#"
type Slot = Empty | Full(Int)

function toBool(of: Slot): Bool {
  return match of {
    Empty => false,
    Full(_) => true,
  }
}

function f(s: Slot): Int {
  if (s) {
    return s
  }
  return 0
}
"#,
    );
}

#[test]
fn custom_tobool_three_ctor_no_narrow() {
    // Three ctors: presence payload not inferred — s stays Slot in then.
    let cs = codes(
        r#"
type Slot = Empty | Full(Int) | Partial(Int)

function toBool(of: Slot): Bool {
  return match of {
    Empty => false,
    Full(_) => true,
    Partial(_) => true,
  }
}

function f(s: Slot): Int {
  if (s) {
    return s
  }
  return 0
}
"#,
    );
    assert!(
        cs.contains(&Code::E0401) || cs.contains(&Code::E0841),
        "codes: {cs:?}"
    );
}

// ── R-ADT-SUBSET: type S = { C… } of Parent ───────────────────────────

#[test]
fn adt_subset_parse_and_assign() {
    check_ok(
        r#"
type HttpMethod = Get | Head | Post | Delete

type CacheableHttp = { Get, Head } of HttpMethod

function log(m: HttpMethod): Int {
  m
  return 0
}

function handle(m: CacheableHttp): Int {
  // subset ≤ parent
  log(m: m)
  return match m {
    Get => 1,
    Head => 2,
  }
}

function intro(unused: Int): CacheableHttp {
  unused
  return Get
}
"#,
    );
}

#[test]
fn adt_subset_rejects_disallowed_ctor() {
    let cs = codes(
        r#"
type HttpMethod = Get | Head | Post

type CacheableHttp = { Get, Head } of HttpMethod

function bad(unused: Int): CacheableHttp {
  unused
  return Post
}
"#,
    );
    assert!(
        cs.contains(&Code::E0401) || cs.contains(&Code::E0841),
        "Post must not inhabit CacheableHttp, codes: {cs:?}"
    );
}

#[test]
fn adt_subset_exhaust_only_listed() {
    check_ok(
        r#"
type HttpMethod = Get | Head | Post

type CacheableHttp = { Get, Head } of HttpMethod

function f(m: CacheableHttp): Int {
  return match m {
    Get => 1,
    Head => 2,
  }
}
"#,
    );
}

#[test]
fn adt_subset_nested_composition() {
    check_ok(
        r#"
type HttpMethod = Get | Head | Post | Delete

type CacheableHttp = { Get, Head } of HttpMethod

type Bytes = Bytes

type CacheableMethod =
  | Http(CacheableHttp)
  | Purge
  | Cached(Bytes)

function f(m: CacheableMethod): Int {
  return match m {
    Http(Get) => 1,
    Http(Head) => 2,
    Purge => 3,
    Cached(b) => {
      b
      produce 4
    },
  }
}

function g(unused: Int): CacheableMethod {
  unused
  return Http(Get)
}
"#,
    );
}

#[test]
fn adt_subset_unknown_ctor_errors() {
    let cs = codes(
        r#"
type HttpMethod = Get | Head

type Bad = { Get, Patch } of HttpMethod
"#,
    );
    assert!(cs.contains(&Code::E0401), "codes: {cs:?}");
}

// ── R-MATCH-RESIDUAL: catch-all typed as remaining constructors ────────

#[test]
fn match_residual_catchall_is_ctor_set() {
    check_ok(
        r#"
type HttpMethod = Get | Head | Post | Delete

type Rest = { Post, Delete } of HttpMethod

function f(m: HttpMethod): Rest {
  return match m {
    Get => Post,
    Head => Delete,
    other => other,
  }
}

function g(m: HttpMethod): HttpMethod {
  return match m {
    Get => Post,
    other => other,
  }
}

function nested(m: HttpMethod): Int {
  return match m {
    Get => 1,
    Head => 2,
    other => match other {
      Post => 3,
      Delete => 4,
    },
  }
}
"#,
    );
}

#[test]
fn match_residual_or_pattern_covers() {
    check_ok(
        r#"
type HttpMethod = Get | Head | Post | Delete

type Rest = { Post, Delete } of HttpMethod

function f(m: HttpMethod): Int {
  return match m {
    Get | Head => 1,
    _ => 2,
  }
}

function asRest(m: HttpMethod): Rest {
  return match m {
    Get | Head => Post,
    other => other,
  }
}
"#,
    );
}

#[test]
fn match_residual_guard_does_not_eliminate() {
    // Guarded arm does not shrink residual for later catch-all.
    check_ok(
        r#"
type HttpMethod = Get | Head | Post

function f(m: HttpMethod, flag: Bool): HttpMethod {
  return match m {
    Get if flag => Get,
    other => other,
  }
}
"#,
    );
}

#[test]
fn match_residual_option_catchall_after_none_is_e0807() {
    // Sole remaining ctor is `Some` — catch-all banned; write `Some(x)`.
    let cs = codes(
        r#"
function f(o: Option<Int>): Int {
  return match o {
    None => 0,
    other => other,
  }
}
"#,
    );
    assert!(
        cs.contains(&Code::E0807),
        "expected E0807 singleton residual catch-all, got {cs:?}"
    );
}

#[test]
fn match_residual_singleton_catchall_is_e0807() {
    let cs = codes(
        r#"
type Path = PathOpaque(String) | PathList(String)

function shorten(path: Path): Path {
  return match path {
    PathList(s) => PathList(s),
    other => other,
  }
}
"#,
    );
    assert!(
        cs.contains(&Code::E0807),
        "expected E0807 when only PathOpaque remains, got {cs:?}"
    );
}

#[test]
fn match_residual_singleton_uses_explicit_ctor() {
    check_ok(
        r#"
type Path = PathOpaque(String) | PathList(String)

function shorten(path: Path): String {
  return match path {
    PathList(s) => s,
    PathOpaque(s) => s,
  }
}
"#,
    );
}

#[test]
fn match_residual_rejects_eliminated_ctor() {
    let cs = codes(
        r#"
type HttpMethod = Get | Head | Post

function f(m: HttpMethod): Int {
  return match m {
    Get => 1,
    Head => 2,
    Get => 3,
    Post => 4,
  }
}
"#,
    );
    // Second Get is redundant (E0802); may also residual-reject.
    assert!(
        cs.contains(&Code::E0802) || cs.contains(&Code::E0401),
        "codes: {cs:?}"
    );
}

// ── private shape fields (R-PRIVATE-FIELD) ────────────────────────────

#[test]
fn private_field_ok_inside_defining_module() {
    check_ok(
        r#"
export type Box = Box(private items: List<Int>)

export function wrap(items: List<Int>): Box {
  return Box(items: items)
}

export function len(of: Box): Int {
  return match of.items {
    [] => 0,
    _ => 1,
  }
}
"#,
    );
}

#[test]
fn private_field_denied_outside_module() {
    let src = r#"
import "ono:set"

export function main(): Int {
  let s = set.from(items: [])
  let xs = s.items
  return 0
}
"#;
    assert!(has_code(src, Code::E0634), "codes: {:?}", codes(src));
}

// ── fixed-width int literal coercion ──────────────────────────────────

#[test]
fn u8_literal_in_range_ok() {
    check_ok(
        r#"
import "ono:u8"

export function main(): Int {
  let other: U8 = 120
  return u8.toInt(of: other)
}
"#,
    );
}

#[test]
fn u8_literal_out_of_range_is_error() {
    let src = r#"
export function main(): Int {
  let some: U8 = 1024
  return 0
}
"#;
    assert!(has_code(src, Code::E0401), "codes: {:?}", codes(src));
    let text = diag_text(src);
    assert!(
        text.contains("1024") && text.contains("U8"),
        "diag should mention range: {text}"
    );
}

#[test]
fn i32_negative_literal_ok() {
    check_ok(
        r#"
import "ono:i32"

export function main(): Int {
  let n: I32 = -1
  return i32.toInt(of: n)
}
"#,
    );
}

#[test]
fn float_literal_ok_int_literal_not_float() {
    check_ok(
        r#"
export function main(): Float {
  let a: Float = 123.3231
  return a
}
"#,
    );
    let src = r#"
export function main(): Float {
  let b: Float = 1
  return b
}
"#;
    assert!(has_code(src, Code::E0401), "codes: {:?}", codes(src));
}

#[test]
fn u8_is_not_int() {
    let src = r#"
export function main(): Int {
  let x: U8 = 1
  return x
}
"#;
    // Return-type mismatches use E0841.
    assert!(has_code(src, Code::E0841), "codes: {:?}", codes(src));
    let text = diag_text(src);
    assert!(text.contains("U8") && text.contains("Int"), "diag: {text}");
}

#[test]
fn record_index_and_has_get() {
    check_ok(
        r#"
import "ono:record"

export function main(): Option<Int> {
  let r = { a: 1, b: 2 }
  let k = "a"
  if (!record.has(record: r, key: k)) {
    panic("assertion failed")
  }
  let viaIndex = r[k]
  viaIndex
  return record.get(record: r, key: "b")
}
"#,
    );
}

#[test]
fn record_index_heterogeneous_rejected() {
    let src = r#"
export function main(): Option<Int> {
  let r = { a: 1, b: "x" }
  return r["a"]
}
"#;
    assert!(has_code(src, Code::E0401), "codes: {:?}", codes(src));
}

#[test]
fn dict_index_ok() {
    check_ok(
        r#"
import "ono:dict"
import { type Entry, Entry } from "ono:dict"

export function main(): Option<Int> {
  let d = dict.from(entries: [Entry(key: "a", value: 1)])
  return d["a"]
}
"#,
    );
}

#[test]
fn record_int_and_fixed_width_keys() {
    check_ok(
        r#"
import "ono:record"

export function main(): Option<Int> {
  let r = { a: 1, b: 2 }
  let i: Int = 0
  let u: U8 = 1
  if (record.has(record: r, key: i)) {
    panic("assertion failed")
  }
  if (record.has(record: r, key: u)) {
    panic("assertion failed")
  }
  let viaIndex = r[i]
  viaIndex
  return record.get(record: r, key: u)
}
"#,
    );
}

#[test]
fn record_float_key_rejected() {
    let src = r#"
import "ono:record"

export function main(): Bool {
  let r = { a: 1 }
  return record.has(record: r, key: 1.5)
}
"#;
    assert!(has_code(src, Code::E0401), "codes: {:?}", codes(src));
}

#[test]
fn record_bool_key_rejected() {
    let src = r#"
export function main(): Option<Int> {
  let r = { a: 1 }
  return r[true]
}
"#;
    assert!(has_code(src, Code::E0401), "codes: {:?}", codes(src));
}

#[test]
fn dict_literal_string_keys() {
    check_ok(
        r#"
import "ono:dict"
import { type Dict } from "ono:dict"

export function main(): Option<String> {
  let d: Dict<String, String> = { "a": "1", "b": "2" }
  return d["a"]
}
"#,
    );
}

#[test]
fn dict_literal_synth_without_annotation_is_record() {
    check_ok(
        r#"
export function main(): Int {
  let a = { "a": "123", "b": "123we" }
  return if (a.a == "123") { produce 1 } else { produce 0 }
}
"#,
    );
}

#[test]
fn untyped_int_key_map_is_record() {
    check_ok(
        r#"
import "ono:record"

export function main(): Option<String> {
  let r = { 1: "x" }
  return r[1]
}
"#,
    );
}

#[test]
fn untyped_empty_braces_is_error() {
    let src = r#"
export function main(): Int {
  let e = {}
  return 0
}
"#;
    assert!(has_code(src, Code::E0401), "codes: {:?}", codes(src));
}

#[test]
fn empty_record_type_is_error() {
    // Written record types (including empty) are E0632 — values only.
    let src = r#"
export function main(): Int {
  let r: {} = { a: 1 }
  return 0
}
"#;
    assert!(has_code(src, Code::E0632), "codes: {:?}", codes(src));
}

#[test]
fn empty_braces_as_empty_record_expected_is_error() {
    // Written `{ x: Int }` type is banned; bare `{}` is not a record value.
    let src = r#"
export function main(): Int {
  let r: { x: Int } = {}
  return 0
}
"#;
    assert!(has_code(src, Code::E0632), "codes: {:?}", codes(src));
}

#[test]
fn dict_literal_empty_needs_annotation() {
    check_ok(
        r#"
import "ono:dict"
import { type Dict } from "ono:dict"

export function main(): Dict<String, Int> {
  let d: Dict<String, Int> = {}
  return d
}
"#,
    );
}

#[test]
fn record_stays_ident_fields() {
    check_ok(
        r#"
export function main(): Int {
  let r = { a: 1, b: 2 }
  return r.a
}
"#,
    );
}

#[test]
fn dict_annotation_on_record_fields_errors() {
    let src = r#"
import "ono:dict"
import { type Dict } from "ono:dict"

export function main(): Dict<String, Int> {
  let d: Dict<String, Int> = { a: 1 }
  return d
}
"#;
    assert!(has_code(src, Code::E0401), "codes: {:?}", codes(src));
}
