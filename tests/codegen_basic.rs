//! Codegen unit tests (M6): emit snippets for literals, match, `?`, self-tail,
//! labeled→positional, records/lists/ADTs.

use std::collections::HashMap;
use std::path::PathBuf;

use ono::ast::Module;
use ono::check::{
    self, ArithDomains, ArithOpTargets, CallProtocols, DictLitAsDict, EmptyDictLits, IndexTargets,
    PayloadUnwraps, TemplateToStrings, ToBoolTargets, VnodeStringCoercions,
};
use ono::codegen::{self, EmitInput, RuntimeLayout};
use ono::diag::{FileId, SourceFile, SourceFileInput};
use ono::lexer;
use ono::parser;

fn parse_check(
    src: &str,
) -> (
    Module,
    CallProtocols,
    ArithDomains,
    ArithOpTargets,
    TemplateToStrings,
    ToBoolTargets,
    IndexTargets,
    EmptyDictLits,
    DictLitAsDict,
    PayloadUnwraps,
    VnodeStringCoercions,
) {
    let file = SourceFile::new(SourceFileInput {
        id: FileId(0),
        name: "t.ono".into(),
        text: src.into(),
    })
    .unwrap();
    let lexed = lexer::lex(&file);
    assert!(lexed.diagnostics().is_empty(), "{:?}", lexed.diagnostics());
    let parsed = parser::parse(&file, lexed).unwrap();
    assert!(
        parsed.diagnostics().is_empty(),
        "{:?}",
        parsed.diagnostics()
    );
    // Graph-aware check so `ono:*` packages under lib/std resolve (R-STD-ONO).
    let checked = check::check_source("t.ono", src);
    assert!(!checked.has_errors(), "{:?}", checked.diagnostics());
    let domains = checked
        .arith_domains_for("t.ono")
        .cloned()
        .unwrap_or_default();
    let ts = checked
        .template_to_strings_for("t.ono")
        .cloned()
        .unwrap_or_default();
    let ops = checked
        .arith_op_targets_for("t.ono")
        .cloned()
        .unwrap_or_default();
    let tb = checked
        .to_bool_targets_for("t.ono")
        .cloned()
        .unwrap_or_default();
    let ix = checked
        .index_targets_for("t.ono")
        .cloned()
        .unwrap_or_default();
    let ed = checked
        .empty_dict_lits_for("t.ono")
        .cloned()
        .unwrap_or_default();
    let dd = checked
        .dict_lit_as_dict_for("t.ono")
        .cloned()
        .unwrap_or_default();
    let pu = checked
        .payload_unwraps_for("t.ono")
        .cloned()
        .unwrap_or_default();
    let vsc = checked
        .vnode_string_coercions_for("t.ono")
        .cloned()
        .unwrap_or_default();
    (
        parsed.module().clone(),
        checked.protocols().clone(),
        domains,
        ops,
        ts,
        tb,
        ix,
        ed,
        dd,
        pu,
        vsc,
    )
}

fn emit_src(src: &str) -> String {
    let (
        module,
        protocols,
        arith_domains,
        arith_op_targets,
        template_to_strings,
        to_bool_targets,
        index_targets,
        empty_dict_lits,
        dict_lit_as_dict,
        payload_unwraps,
        vnode_string_coercions,
    ) = parse_check(src);
    let out = PathBuf::from(env!("CARGO_TARGET_TMPDIR")).join("codegen_emit");
    std::fs::create_dir_all(&out).unwrap();
    let runtime_src = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("lib/runtime");
    let runtime_out = out.join("runtime");
    // Ensure runtime exists for path resolution (copy once).
    if !runtime_out.join("ono_runtime.mjs").is_file() {
        codegen::copy_runtime_into(&out, &runtime_src).unwrap();
    }
    let runtime = RuntimeLayout {
        source_root: runtime_src,
        out_runtime: runtime_out,
    };
    let output_path = out.join("t.mjs");
    let source_path = PathBuf::from("t.ono");
    let user = HashMap::new();
    let result = codegen::emit_module(EmitInput {
        module_path: "t.ono",
        source_path: &source_path,
        output_path: &output_path,
        module: &module,
        protocols: &protocols,
        arith_domains: &arith_domains,
        arith_op_targets: &arith_op_targets,
        template_to_strings: &template_to_strings,
        to_bool_targets: &to_bool_targets,
        index_targets: &index_targets,
        empty_dict_lits: &empty_dict_lits,
        dict_lit_as_dict: &dict_lit_as_dict,
        payload_unwraps: &payload_unwraps,
        vnode_string_coercions: &vnode_string_coercions,
        user_module_outputs: &user,
        runtime: &runtime,
    })
    .unwrap();
    result.source
}

#[test]
fn emit_literals_and_list() {
    let js = emit_src(
        r#"
export function main(): Int {
  let xs = [1, 2, 3]
  let s = "hi"
  let b = true
  xs
  s
  b
  return 0
}
"#,
    );
    assert!(js.contains("__ono.list"), "{js}");
    assert!(js.contains("\"hi\""), "{js}");
    assert!(js.contains("true"), "{js}");
    assert!(js.contains("export function main"), "{js}");
}

#[test]
fn emit_match_and_option() {
    let js = emit_src(
        r#"
export function describe(of: Option<Int>): String {
  return match of {
    None => "none",
    Some(n) => {
      n
      produce "some"
    },
  }
}
"#,
    );
    assert!(
        js.contains("ctorTag(\"None\")") || js.contains("ctorTag('None')"),
        "{js}"
    );
    assert!(js.contains("Some") || js.contains("ctorTag"), "{js}");
}

#[test]
fn emit_option_if_payload_unwrap() {
    // R-FLOW-REFINE: after `if (o)`, uses of `o` are the payload (`.value`).
    let js = emit_src(
        r#"
export function f(o: Option<Int>): Int {
  if (o) {
    return o
  }
  return 0
}
"#,
    );
    assert!(
        js.contains(".value"),
        "expected payload unwrap .value in emit:\n{js}"
    );
}

#[test]
fn emit_or_pattern_string_literals() {
    let js = emit_src(
        r#"
export function special(scheme: String): Int {
  return match scheme {
    "ftp" | "http" | "https" => 1,
    _ => 0,
  }
}
"#,
    );
    // Disjunction of string equality tests.
    assert!(
        js.contains("=== \"ftp\"") || js.contains("=== 'ftp'"),
        "{js}"
    );
    assert!(js.contains("||"), "{js}");
    assert!(js.contains("http"), "{js}");
}

#[test]
fn emit_or_pattern_nullary_ctors() {
    let js = emit_src(
        r#"
type Method =
  | Get
  | Head
  | Post

export function isRead(m: Method): Int {
  return match m {
    Get | Head => 1,
    Post => 0,
  }
}
"#,
    );
    assert!(js.contains("Get") && js.contains("Head"), "{js}");
    assert!(js.contains("||"), "{js}");
}

#[test]
fn emit_try_uses_prop() {
    let js = emit_src(
        r#"type Fail = | Fail

export function unwrap(of: Result<Int, Fail>): Result<Int, Fail> {
  let x = try of
  return Ok(x)
}
"#,
    );
    assert!(js.contains("__ono.prop"), "{js}");
    assert!(js.contains("__ono_prop"), "{js}");
}

#[test]
fn emit_self_tail_uses_while() {
    let js = emit_src(
        r#"
export function sum(of: List<Int>, acc: Int): Result<Int, ArithError> {
  return match of {
    [] => Ok(acc),
    [x, ...rest] => {
      let next = try acc + x
      produce sum(of: rest, acc: next)
    },
  }
}
"#,
    );
    assert!(js.contains("while (true)"), "{js}");
    assert!(js.contains("continue"), "{js}");
}

#[test]
fn emit_string_plus_uses_string_add() {
    let js = emit_src(
        r#"
export function greet(name: String): String { return "hello " + name }
"#,
    );
    // R-OP-OVERLOAD: String+String calls std/ono/string.add (not raw numAdd).
    assert!(
        js.contains("string.add") || js.contains("__ts_string.add"),
        "{js}"
    );
    assert!(!js.contains("__ono.numAdd"), "{js}");
}

#[test]
fn emit_labeled_call_positional() {
    let js = emit_src(
        r#"
import "ono:list"

export function go(xs: List<Int>): Result<Int, ArithError> { return list.length(of: xs) }
"#,
    );
    // length(of: xs) → positional length(xs); module field access may parenthesize.
    assert!(
        (js.contains("list.length(") || js.contains(").length(")) && js.contains("xs"),
        "{js}"
    );
}

#[test]
fn emit_strips_tests() {
    let js = emit_src(
        r#"
export function f(unused: Int): Int {
  unused
  return 1
}

test "skipped" { return true }
"#,
    );
    assert!(!js.contains("skipped"), "{js}");
    assert!(!js.contains("return true"), "{js}");
}

#[test]
fn emit_adt_single_and_multi() {
    let js = emit_src(
        r#"
type Point = Point(x: Int, y: Int)
type Opt =
  | Present(Int)
  | Missing

export function origin(unused: Int): Point {
  unused
  return Point(x: 0, y: 0)
}

export function miss(unused: Int): Opt {
  unused
  return Missing
}
"#,
    );
    // Single-ctor: record (no tag helper shapeCtor with tag) — Point uses record.
    assert!(js.contains("function Point"), "{js}");
    assert!(js.contains("Missing") || js.contains("nullaryCtor"), "{js}");
}

#[test]
fn emit_record_frozen() {
    let js = emit_src(
        r#"
export function p(unused: Int): Int {
  unused
  let r = { x: 1, y: 2 }
  return r.x
}
"#,
    );
    assert!(js.contains("__ono.record"), "{js}");
}

#[test]
fn emit_strips_type_only_named_imports() {
    // Abstract / ADT type names erase at runtime; only ctors need ESM bindings.
    let js = emit_src(
        r#"
import { type OutOfRange } from "ono:core"
import "ono:u8"

export function go(unused: Int): Result<U8, OutOfRange> {
  unused
  return u8.fromInt(of: 300)
}
"#,
    );
    assert!(
        !js.contains("import { OutOfRange }") && !js.contains("{ OutOfRange }"),
        "type-only import must not emit a JS binding:\n{js}"
    );
    assert!(js.contains("std/ono/u8") || js.contains("std/ono/core"), "{js}");
}

#[test]
fn named_ctor_import_from_user_module_builds() {
    // Multi-file named constructor import must load + emit + run under node.
    let dir = PathBuf::from(env!("CARGO_TARGET_TMPDIR"))
        .join(format!("named_ctor_{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).unwrap();
    std::fs::write(
        dir.join("shapes.ono"),
        r#"export type Shape =
  | Circle(radius: Float)
  | Rect(w: Float, h: Float)

export function area(of: Shape): Result<Float, ArithError> {
  return match of {
    Circle(radius: r) => {
      let r2 = try r * r
      produce 3.14 * r2
    },
    Rect(w: w, h: h) => w * h,
  }
}
"#,
    )
    .unwrap();
    let use_path = dir.join("use.ono");
    std::fs::write(
        &use_path,
        r#"import { Circle } from "file:./shapes.ono"
import "file:./shapes.ono"
import "ono:log"

export function main(): Int {
  let s = Circle(radius: 2.0)
  if (!(match shapes.area(of: s) {
    Ok(a) => a > 0.0,
    Err(e) => {
      e
      produce false
    },
  })) {
    panic("assertion failed")
  }
  log.info(message: "named ok")
  return 0
}
"#,
    )
    .unwrap();
    let out = dir.join("out");
    use std::ffi::OsString;
    let args: Vec<OsString> = vec![
        "build".into(),
        use_path.as_os_str().to_os_string(),
        "--out".into(),
        out.as_os_str().to_os_string(),
    ];
    let mut stdout = Vec::new();
    let mut stderr = Vec::new();
    let code = ono::cli::run(ono::cli::CliInvocation {
        args: &args,
        io: ono::cli::CliIo {
            stdout: &mut stdout,
            stderr: &mut stderr,
        },
    });
    assert_eq!(
        code,
        0,
        "stdout={}\nstderr={}",
        String::from_utf8_lossy(&stdout),
        String::from_utf8_lossy(&stderr)
    );
    let run_main = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("lib/runtime/run_main.mjs");
    let status = std::process::Command::new("node")
        .arg(&run_main)
        .arg(out.join("use.mjs"))
        .status()
        .expect("node");
    assert!(status.success(), "node failed: {status:?}");
}

#[test]
fn emit_record_index_uses_record_get() {
    let js = emit_src(
        r#"
export function main(): Option<Int> {
  let r = { a: 1, b: 2 }
  let k = "a"
  return r[k]
}
"#,
    );
    assert!(
        js.contains("record") && js.contains(".get("),
        "expected record.get for index: {js}"
    );
}

#[test]
fn emit_dict_literal() {
    let js = emit_src(
        r#"
import "ono:dict"
import { type Dict } from "ono:dict"

export function main(): Dict<String, Int> {
  let d: Dict<String, Int> = { "a": 1, "b": 2 }
  return d
}
"#,
    );
    assert!(
        js.contains(".from(") && js.contains("key:") && js.contains("value:"),
        "expected dict.from with Entry-shaped records: {js}"
    );
}
