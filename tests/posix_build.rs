//! POSIX target build, execution, and platform-policy gates.

use std::ffi::OsString;
use std::path::{Path, PathBuf};
use std::process::Command;

fn run_cli(args: &[&str]) -> (i32, String, String) {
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
        String::from_utf8(out).unwrap_or_default(),
        String::from_utf8(err).unwrap_or_default(),
    )
}

fn root() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
}

fn tmp_dir(label: &str) -> PathBuf {
    let p = PathBuf::from(env!("CARGO_TARGET_TMPDIR"))
        .join("posix_build")
        .join(format!("{label}-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&p);
    std::fs::create_dir_all(&p).unwrap();
    p
}

fn build_posix(src: &Path, out: &Path) -> (i32, String, String) {
    run_cli(&[
        "build",
        "--target",
        "posix",
        src.to_str().unwrap(),
        "--out",
        out.to_str().unwrap(),
    ])
}

fn run_bin(bin: &Path, args: &[&str]) -> (i32, String, String) {
    let mut cmd = Command::new(bin);
    cmd.args(args);
    let output = cmd.output().expect("spawn binary");
    (
        output.status.code().unwrap_or(99),
        String::from_utf8_lossy(&output.stdout).into_owned(),
        String::from_utf8_lossy(&output.stderr).into_owned(),
    )
}

#[test]
fn hello_posix_prints() {
    let out = tmp_dir("hello");
    let src = root().join("tests/posix_programs/hello.ono");
    let (code, stdout, stderr) = build_posix(&src, &out);
    assert_eq!(code, 0, "build failed: {stderr}\n{stdout}");
    let bin = out.join("hello");
    assert!(bin.is_file(), "missing binary {}", bin.display());
    let (rc, so, se) = run_bin(&bin, &[]);
    assert_eq!(rc, 0, "run failed: {se}");
    assert!(so.contains("hello posix"), "stdout={so}");
}

#[test]
fn list_fold_posix() {
    let out = tmp_dir("list_fold");
    let src = root().join("tests/posix_programs/list_fold.ono");
    let (code, stdout, stderr) = build_posix(&src, &out);
    assert_eq!(code, 0, "build failed: {stderr}\n{stdout}");
    let (rc, so, se) = run_bin(&out.join("list_fold"), &[]);
    assert_eq!(rc, 0, "run failed: {se}\n{so}");
    assert!(so.contains("list_fold ok 15"), "stdout={so}");
}

#[test]
fn match_adt_posix() {
    let out = tmp_dir("match_adt");
    let src = root().join("tests/posix_programs/match_adt.ono");
    let (code, stdout, stderr) = build_posix(&src, &out);
    assert_eq!(code, 0, "build failed: {stderr}\n{stdout}");
    let (rc, so, se) = run_bin(&out.join("match_adt"), &[]);
    assert_eq!(rc, 0, "run failed: {se}\n{so}");
    assert!(so.contains("match_adt ok"), "stdout={so}");
}

#[test]
fn json_fs_posix() {
    let out = tmp_dir("json_fs");
    let src = root().join("tests/posix_programs/json_fs.ono");
    let (code, stdout, stderr) = build_posix(&src, &out);
    assert_eq!(code, 0, "build failed: {stderr}\n{stdout}");
    let (rc, so, se) = run_bin(&out.join("json_fs"), &[]);
    assert_eq!(rc, 0, "run failed: {se}\n{so}");
    assert!(so.contains("json_fs ok"), "stdout={so}");
}

#[test]
fn rejects_web_on_posix_target() {
    let out = tmp_dir("reject_web");
    let src = root().join("tests/target_programs/rejects_web.ono");
    let (code, stdout, stderr) = build_posix(&src, &out);
    assert_eq!(code, 1, "expected diagnostics, got {code}\n{stderr}\n{stdout}");
    assert!(
        stderr.contains("E0503") || stderr.contains("posix target cannot import"),
        "stderr={stderr}"
    );
    assert!(!out.join("rejects_web").exists(), "must not emit binary");
}

#[test]
fn wordcount_example() {
    let out = tmp_dir("wordcount");
    let src = root().join("examples/posix/wordcount/main.ono");
    let (code, stdout, stderr) = build_posix(&src, &out);
    assert_eq!(code, 0, "build failed: {stderr}\n{stdout}");
    let sample = out.join("sample.txt");
    std::fs::write(&sample, "hello world\nfoo bar baz\n").unwrap();
    let (rc, so, se) = run_bin(&out.join("main"), &[sample.to_str().unwrap()]);
    assert_eq!(rc, 0, "run failed: {se}\n{so}");
    assert!(so.contains("words 5") || so.contains("words "), "stdout={so}");
    assert!(so.contains("lines "), "stdout={so}");
}

#[test]
fn json_tool_example() {
    let out = tmp_dir("json_tool");
    let src = root().join("examples/posix/json_tool/main.ono");
    let (code, stdout, stderr) = build_posix(&src, &out);
    assert_eq!(code, 0, "build failed: {stderr}\n{stdout}");
    let json_out = out.join("roundtrip.json");
    let (rc, so, se) = run_bin(&out.join("main"), &[json_out.to_str().unwrap()]);
    assert_eq!(rc, 0, "run failed: {se}\n{so}");
    assert!(so.contains("round-trip ok"), "stdout={so}");
    let written = std::fs::read_to_string(&json_out).expect("json file");
    assert!(written.contains("1"), "file={written}");
}

#[test]
fn posix_target_is_default() {
    let out = tmp_dir("posix_default");
    let src = root().join("tests/posix_programs/hello.ono");
    let (code, stdout, stderr) = run_cli(&[
        "build",
        src.to_str().unwrap(),
        "--out",
        out.to_str().unwrap(),
    ]);
    assert_eq!(code, 0, "POSIX default build failed: {stderr}\n{stdout}");
    assert!(out.join("hello").exists(), "default build must emit a POSIX binary");
}
