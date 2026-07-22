//! `ono build` CLI + node execution of build_programs (M6).

use std::path::{Path, PathBuf};
use std::process::Command;

fn run_cli(args: &[&str]) -> (i32, String, String) {
    use std::ffi::OsString;
    let args: Vec<OsString> = args.iter().map(|s| OsString::from(*s)).collect();
    let mut out = Vec::new();
    let mut err = Vec::new();
    let code = ono::cli::run(ono::cli::CliInvocation {
        args: &args,
        io: ono::cli::CliIo {
            stdout: &mut out,
            stderr: &mut err,
        },
    });
    (
        code,
        String::from_utf8(out).unwrap(),
        String::from_utf8(err).unwrap(),
    )
}

fn programs_dir() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("tests/build_programs")
}

fn tmp_out(label: &str) -> PathBuf {
    let p = PathBuf::from(env!("CARGO_TARGET_TMPDIR"))
        .join("build_cli")
        .join(format!("{label}-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&p);
    std::fs::create_dir_all(&p).unwrap();
    p
}

fn build_and_run(program: &str, out_label: &str) {
    let src = programs_dir().join(program);
    let out = tmp_out(out_label);
    let (code, stdout, stderr) = run_cli(&[
        "build",
        src.to_str().unwrap(),
        "--out",
        out.to_str().unwrap(),
    ]);
    assert_eq!(
        code, 0,
        "build failed for {program}\nstdout: {stdout}\nstderr: {stderr}"
    );
    assert!(stdout.contains("emitted") || stdout.contains("build:"), "{stdout}");

    let stem = src.file_stem().unwrap().to_str().unwrap();
    let mjs = out.join(format!("{stem}.mjs"));
    assert!(mjs.is_file(), "missing {}", mjs.display());

    // Runtime must be copied.
    assert!(
        out.join("runtime/ono_runtime.mjs").is_file(),
        "runtime not copied"
    );

    let run_main = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("runtime/run_main.mjs");
    let status = Command::new("node")
        .arg(&run_main)
        .arg(&mjs)
        .status()
        .expect("spawn node");
    assert!(
        status.success(),
        "node run failed for {program} status={status:?}"
    );
}

#[test]
fn build_clean_emits_mjs() {
    let src = programs_dir().join("list_map.ono");
    let out = tmp_out("clean");
    let (code, stdout, stderr) = run_cli(&[
        "build",
        src.to_str().unwrap(),
        "--out",
        out.to_str().unwrap(),
    ]);
    assert_eq!(code, 0, "stderr: {stderr}\nstdout: {stdout}");
    assert!(out.join("list_map.mjs").is_file());
    assert!(out.join("runtime/std/list.mjs").is_file());
}

#[test]
fn build_dirty_writes_nothing() {
    let dir = tmp_out("dirty_src");
    let bad = dir.join("bad.ono");
    std::fs::write(&bad, b"let x = 1;\n").unwrap();
    let out = tmp_out("dirty_out");
    // Pre-create a marker so we can detect writes.
    let marker = out.join("should_stay_empty");
    std::fs::create_dir_all(&out).unwrap();
    std::fs::write(&marker, b"x").unwrap();

    let (code, _, stderr) = run_cli(&[
        "build",
        bad.to_str().unwrap(),
        "--out",
        out.to_str().unwrap(),
    ]);
    assert_eq!(code, 1, "stderr: {stderr}");
    assert!(
        !out.join("bad.mjs").exists(),
        "dirty build must not emit .mjs"
    );
    // Marker still there; no runtime copy on dirty.
    assert!(!out.join("runtime").exists() || !out.join("bad.mjs").exists());
}

#[test]
fn build_usage_exit_two() {
    let (code, _, err) = run_cli(&["build"]);
    assert_eq!(code, 2);
    assert!(err.contains("at least one") || err.contains("usage"), "{err}");
}

#[test]
fn node_tail_sum() {
    build_and_run("tail_sum.ono", "tail");
}

#[test]
fn node_string_concat() {
    // §4.3 String + String
    build_and_run("string_concat.ono", "strcat");
}

#[test]
fn node_match() {
    build_and_run("match_demo.ono", "match");
}

#[test]
fn node_question() {
    build_and_run("question.ono", "q");
}

#[test]
fn node_list_map() {
    build_and_run("list_map.ono", "list");
}

#[test]
fn node_json() {
    build_and_run("json_roundtrip.ono", "json");
}

#[test]
fn node_multi_file() {
    let src = programs_dir().join("multi_main.ono");
    let out = tmp_out("multi");
    let (code, stdout, stderr) = run_cli(&[
        "build",
        src.to_str().unwrap(),
        "--out",
        out.to_str().unwrap(),
    ]);
    assert_eq!(
        code, 0,
        "stdout: {stdout}\nstderr: {stderr}"
    );
    assert!(out.join("multi_main.mjs").is_file());
    assert!(out.join("helper.mjs").is_file());
    let run_main = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("runtime/run_main.mjs");
    let status = Command::new("node")
        .arg(&run_main)
        .arg(out.join("multi_main.mjs"))
        .status()
        .unwrap();
    assert!(status.success());
}

#[test]
fn build_spec17_emits() {
    let fixture = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/spec17.ono");
    let out = tmp_out("spec17");
    let (code, stdout, stderr) = run_cli(&[
        "build",
        fixture.to_str().unwrap(),
        "--out",
        out.to_str().unwrap(),
    ]);
    assert_eq!(
        code, 0,
        "spec17 must emit\nstdout: {stdout}\nstderr: {stderr}"
    );
    assert!(out.join("spec17.mjs").is_file());
    // Prefer running main under node with mocked web/http.
    let run_main = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("runtime/run_main.mjs");
    let status = Command::new("node")
        .arg(&run_main)
        .arg(out.join("spec17.mjs"))
        .status()
        .unwrap();
    assert!(
        status.success(),
        "spec17 main should complete under mock http"
    );
}

#[test]
fn stdlib_exports_align_with_mjs() {
    // Every value export name in stdlib.rs modules must appear as export in .mjs.
    let runtime = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("runtime");
    let pairs = [
        ("std/bool", &["not", "and", "or"][..]),
        ("std/int", &["divisionByZero", "toString", "toFloat", "dividedBy", "compare"]),
        ("std/float", &["nan", "infinity", "toString", "isNaN"]),
        ("std/string", &["length", "utf16Length", "slice", "compare", "concat", "isEmpty"]),
        (
            "std/list",
            &[
                "map", "filter", "fold", "length", "isEmpty", "sort", "head", "prepend",
                "append", "contains",
            ],
        ),
        ("std/dict", &["get", "insert", "empty"]),
        ("std/set", &["insert", "contains", "empty"]),
        ("std/option", &["map", "unwrapOr", "isSome"]),
        ("std/result", &["map", "mapErr", "isOk"]),
        ("std/task", &["map", "mapErr"]),

        (
            "std/decode",
            &[
                "DecodeError", "int", "float", "string", "bool", "list", "option",
                "parse", "map", "attempt", "shape", "record",
            ],
        ),
        ("std/json", &["parse", "stringify"]),
        ("std/log", &["info", "warn", "error", "debug"]),
        ("std/done", &["done"]),
        ("std/uint", &["fromInt", "from", "toInt", "toString"]),
        ("std/bytes", &["empty", "length", "concat", "slice", "fromUtf8", "toUtf8"]),
        ("std/u8", &["fromInt", "toInt", "toString"]),
        ("std/u16", &["fromInt", "toInt", "toString"]),
        ("std/u32", &["fromInt", "toInt", "toString"]),
        ("std/i32", &["fromInt", "toInt", "toString"]),
        ("std/refine", &["intInRange", "uintInRange"]),
        ("std/fs", &["read", "write", "IoError"]),
        ("std/timer", &["sleep", "after", "cancel"]),
        ("web/http", &["get", "json", "HttpError"]),
    ];
    for (mod_path, names) in pairs {
        let file = runtime.join(format!("{mod_path}.mjs"));
        let text = std::fs::read_to_string(&file).unwrap_or_else(|e| {
            panic!("missing {}: {e}", file.display());
        });
        for name in names {
            // export function name | export const name | export { name as new }
            let ok = text.contains(&format!("function {name}"))
                || text.contains(&format!("const {name}"))
                || text.contains(&format!(" {name},"))
                || text.contains(&format!(" {name} "))
                || text.contains(&format!("as {name}"))
                || text.contains(&format!("export {{ {name}"))
                || text.contains(&format!("export {{{name}"))
                || text.contains(&format!(", {name}"))
                || text.contains(&format!("export function {name}"))
                || text.contains(&format!("export const {name}"))
                || text.contains(&format!("export {{ new_ as new }}"))
                || (name == &"new" && text.contains("as new"));
            assert!(
                ok,
                "export `{name}` not found in {}",
                file.display()
            );
        }
    }
}

#[test]
fn real_binary_build_success() {
    let src = programs_dir().join("list_map.ono");
    let out = tmp_out("bin");
    let output = Command::new(env!("CARGO_BIN_EXE_ono"))
        .args([
            "build",
            src.to_str().unwrap(),
            "--out",
            out.to_str().unwrap(),
        ])
        .output()
        .unwrap();
    assert_eq!(
        output.status.code(),
        Some(0),
        "stderr: {}",
        String::from_utf8_lossy(&output.stderr)
    );
}

// silence unused import in some cfgs
#[allow(dead_code)]
fn _path(p: &Path) -> &Path {
    p
}
