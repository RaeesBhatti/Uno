//! CLI exit-code contract tests (PLAN.md, M1 scope item 1): one test per row
//! of the contract, against real files on a real filesystem (CLAUDE.md
//! law 10).

use std::path::PathBuf;

fn run_cli(args: &[&str]) -> (i32, String, String) {
    let args: Vec<String> = args.iter().map(|s| s.to_string()).collect();
    let mut out = Vec::new();
    let mut err = Vec::new();
    let code = slate::cli::run(&args, &mut out, &mut err);
    (
        code,
        String::from_utf8(out).unwrap(),
        String::from_utf8(err).unwrap(),
    )
}

fn tmp(name: &str, bytes: &[u8]) -> String {
    let dir = PathBuf::from(env!("CARGO_TARGET_TMPDIR"));
    std::fs::create_dir_all(&dir).unwrap();
    let path = dir.join(name);
    std::fs::write(&path, bytes).unwrap();
    path.to_str().unwrap().to_string()
}

#[test]
fn lexable_file_exits_zero() {
    let f = tmp("ok.slate", b"let x = 1\n");
    let (code, out, err) = run_cli(&["check", &f]);
    assert_eq!(code, 0, "stderr: {err}");
    assert!(out.contains("ok"));
    // The M1 caveat is printed honestly.
    assert!(err.contains("parse/typecheck not yet implemented"));
}

#[test]
fn unlexable_file_exits_one_with_rendered_diagnostic() {
    let f = tmp("bad.slate", b"let x = 1;\n");
    let (code, _, err) = run_cli(&["check", &f]);
    assert_eq!(code, 1);
    assert!(err.contains("error[E0001]"), "{err}");
    assert!(err.contains("no semicolons"), "{err}");
}

#[test]
fn diagnostics_over_the_render_cap_get_a_summary_with_the_true_count() {
    // 25 `;` on one line: over the 20-per-file render cap. The summary line
    // appears and the TRUE total is still reported (and exits 1).
    let f = tmp("many.slate", ";".repeat(25).as_bytes());
    let (code, _, err) = run_cli(&["check", &f]);
    assert_eq!(code, 1);
    assert_eq!(err.matches("error[E0001]").count(), 20, "{err}");
    assert!(err.contains("... and 5 more errors"), "{err}");
    assert!(err.contains("25 error(s)"), "{err}");
}

#[test]
fn nonexistent_file_is_clean_exit_two() {
    let (code, _, err) = run_cli(&["check", "/no/such/file.slate"]);
    assert_eq!(code, 2);
    assert!(err.contains("cannot read"), "{err}");
}

#[test]
fn directory_is_clean_exit_two() {
    let dir = env!("CARGO_TARGET_TMPDIR");
    let (code, _, err) = run_cli(&["check", dir]);
    assert_eq!(code, 2);
    assert!(err.contains("cannot read"), "{err}");
}

#[test]
fn non_utf8_file_is_clean_exit_two() {
    let f = tmp("bin.slate", &[0xFF, 0xFE, 0x00, 0x41]);
    let (code, _, err) = run_cli(&["check", &f]);
    assert_eq!(code, 2);
    assert!(err.contains("cannot read"), "{err}");
}

#[test]
fn mixed_failure_classes_report_all_and_exit_max_severity() {
    let bad = tmp("mixed-bad.slate", b"@\n");
    let (code, _, err) = run_cli(&["check", "/no/such/file.slate", &bad]);
    assert_eq!(code, 2, "usage/IO (2) beats diagnostics (1)");
    // BOTH files were processed and reported.
    assert!(err.contains("cannot read"), "{err}");
    assert!(err.contains("error[E0001]"), "{err}");
}

#[test]
fn zero_file_check_is_usage_error() {
    let (code, _, err) = run_cli(&["check"]);
    assert_eq!(code, 2);
    assert!(err.contains("at least one input file"), "{err}");
}

#[test]
fn fmt_and_build_exit_two_until_implemented() {
    let f = tmp("app.slate", b"let x = 1\n");
    let (code, _, err) = run_cli(&["fmt", &f]);
    assert_eq!(code, 2);
    assert!(err.contains("not implemented until M3"), "{err}");
    let (code, _, err) = run_cli(&["build", &f]);
    assert_eq!(code, 2);
    assert!(err.contains("not implemented until M6"), "{err}");
}

#[test]
fn no_args_and_unknown_subcommand_are_usage_errors() {
    assert_eq!(run_cli(&[]).0, 2);
    assert_eq!(run_cli(&["frobnicate"]).0, 2);
}

// ── the real binary ─────────────────────────────────────────────────────
// The tests above call `cli::run` in-process; these spawn the compiled
// `slate` binary to prove main.rs actually wires argv/stdout/stderr/exit
// code to it (law 10 — the deliverable is the binary, not the library).

fn run_bin(args: &[&str]) -> std::process::Output {
    std::process::Command::new(env!("CARGO_BIN_EXE_slate"))
        .args(args)
        .output()
        .expect("spawn the slate binary")
}

#[test]
fn real_binary_honors_the_exit_code_contract() {
    let ok = tmp("bin-ok.slate", b"let x = 1\n");
    let bad = tmp("bin-bad.slate", b"let x = 1;\n");

    let out = run_bin(&["check", &ok]);
    assert_eq!(out.status.code(), Some(0));

    let out = run_bin(&["check", &bad]);
    assert_eq!(out.status.code(), Some(1));
    assert!(String::from_utf8_lossy(&out.stderr).contains("error[E0001]"));

    assert_eq!(run_bin(&["check"]).status.code(), Some(2));
    assert_eq!(run_bin(&["fmt", &ok]).status.code(), Some(2));
    assert_eq!(run_bin(&["build", &ok]).status.code(), Some(2));
    assert_eq!(run_bin(&[]).status.code(), Some(2));
}

#[test]
fn spec_section_17_program_checks_clean_through_the_cli() {
    // The M1 exit criterion verbatim: `slate check` on the spec's §17
    // complete program lexes with zero errors — through the subcommand,
    // not just the lexer API (tests/spec17.rs covers that level).
    let fixture = concat!(env!("CARGO_MANIFEST_DIR"), "/tests/fixtures/spec17.slate");
    let out = run_bin(&["check", fixture]);
    assert_eq!(
        out.status.code(),
        Some(0),
        "stderr: {}",
        String::from_utf8_lossy(&out.stderr)
    );
    assert!(String::from_utf8_lossy(&out.stdout).contains("ok"));
}
