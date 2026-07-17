//! CLI exit-code contract tests (PLAN.md, M1 scope item 1): one test per row
//! of the contract, against real files on a real filesystem (CLAUDE.md
//! law 10).

use std::path::PathBuf;

fn run_cli(args: &[&str]) -> (i32, String, String) {
    let args: Vec<String> = args.iter().map(|s| s.to_string()).collect();
    let mut out = Vec::new();
    let mut err = Vec::new();
    let code = ono::cli::run(&args, &mut out, &mut err);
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
    let f = tmp("ok.ono", b"let x = 1\n");
    let (code, out, err) = run_cli(&["check", &f]);
    assert_eq!(code, 0, "stderr: {err}");
    assert!(out.contains("ok"));
    // The M2 caveat is printed honestly (lex+parse, typecheck still pending).
    assert!(err.contains("lexes and parses only; typecheck not yet implemented"));
}

#[test]
fn parse_error_file_exits_one_with_rendered_diagnostic() {
    // Lexes clean, fails at parse (bare expression at module level → E0013).
    let f = tmp("parse-bad.ono", b"1\n");
    let (code, _, err) = run_cli(&["check", &f]);
    assert_eq!(code, 1, "stderr: {err}");
    assert!(err.contains("error[E0013]"), "{err}");
    assert!(err.contains("1 error(s)"), "{err}");
}

#[test]
fn multi_error_file_renders_every_error_and_the_count() {
    // Two independent parse errors in one file: both must render, and the
    // footer must report the true total (M2 multi-error recovery contract).
    let f = tmp("multi-err.ono", b"let x = _\nlet y = _\n");
    let (code, _, err) = run_cli(&["check", &f]);
    assert_eq!(code, 1, "stderr: {err}");
    assert_eq!(err.matches("error[E").count(), 2, "{err}");
    assert!(err.contains("2 error(s)"), "{err}");
}

#[test]
fn unlexable_file_exits_one_with_rendered_diagnostic() {
    let f = tmp("bad.ono", b"let x = 1;\n");
    let (code, _, err) = run_cli(&["check", &f]);
    assert_eq!(code, 1);
    assert!(err.contains("error[E0001]"), "{err}");
    assert!(err.contains("no semicolons"), "{err}");
}

#[test]
fn diagnostics_over_the_render_cap_get_a_summary_with_the_true_count() {
    // 25 `;` on one line: over the 20-per-file render cap. The summary line
    // appears and the TRUE total is still reported (and exits 1).
    let f = tmp("many.ono", ";".repeat(25).as_bytes());
    let (code, _, err) = run_cli(&["check", &f]);
    assert_eq!(code, 1);
    assert_eq!(err.matches("error[E0001]").count(), 20, "{err}");
    assert!(err.contains("... and 5 more errors"), "{err}");
    assert!(err.contains("25 error(s)"), "{err}");
}

#[test]
fn nonexistent_file_is_clean_exit_two() {
    let (code, _, err) = run_cli(&["check", "/no/such/file.ono"]);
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
    let f = tmp("bin.ono", &[0xFF, 0xFE, 0x00, 0x41]);
    let (code, _, err) = run_cli(&["check", &f]);
    assert_eq!(code, 2);
    assert!(err.contains("cannot read"), "{err}");
}

#[test]
fn mixed_failure_classes_report_all_and_exit_max_severity() {
    let bad = tmp("mixed-bad.ono", b"@\n");
    let (code, _, err) = run_cli(&["check", "/no/such/file.ono", &bad]);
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
    let f = tmp("app.ono", b"let x = 1\n");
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
// `ono` binary to prove main.rs actually wires argv/stdout/stderr/exit
// code to it (law 10 — the deliverable is the binary, not the library).

fn run_bin(args: &[&str]) -> std::process::Output {
    std::process::Command::new(env!("CARGO_BIN_EXE_ono"))
        .args(args)
        .output()
        .expect("spawn the ono binary")
}

#[test]
fn real_binary_honors_the_exit_code_contract() {
    let ok = tmp("bin-ok.ono", b"let x = 1\n");
    let bad = tmp("bin-bad.ono", b"let x = 1;\n");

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
    // The M2 exit criterion: `ono check` on the spec's §17 complete program
    // lexes AND parses with zero errors — through the subcommand, not just
    // the library API (tests/spec17.rs covers that level).
    let fixture = concat!(env!("CARGO_MANIFEST_DIR"), "/tests/fixtures/spec17.ono");
    let out = run_bin(&["check", fixture]);
    assert_eq!(
        out.status.code(),
        Some(0),
        "stderr: {}",
        String::from_utf8_lossy(&out.stderr)
    );
    assert!(String::from_utf8_lossy(&out.stdout).contains("ok"));
}

#[test]
fn deep_nesting_via_real_binary_exits_one_with_e0024() {
    // Process-level half of R-M2-18 (PLAN.md): only a spawned CLI proves the
    // diagnostic path (exit 1 + E0024) rather than a panic/signal. Test
    // threads have different stack sizes, and `cli::run` in-process would
    // not catch a process-level crash.
    //
    // Nesting sits in declaration position: a module-level bare `(` is
    // E0013 and never recurses.
    //
    // The CLI binary itself runs on a dedicated 64 MiB stack (main.rs,
    // R-M2-18), so under DEFAULT process limits the depth gate fires before
    // any stack overflow. This test must not raise RLIMIT_STACK — that would
    // mask a regression if the dedicated-thread stack were removed.
    let mut src = String::from("let x = ");
    src.push_str(&"(".repeat(10_000));
    src.push('1');
    src.push_str(&")".repeat(10_000));
    src.push('\n');
    let f = tmp("deep-nest.ono", src.as_bytes());

    let out = run_bin(&["check", &f]);
    assert_eq!(
        out.status.code(),
        Some(1),
        "expected exit 1 (E0024), got {:?} — signal would mean stack overflow. stderr: {}",
        out.status.code(),
        String::from_utf8_lossy(&out.stderr)
    );
    let err = String::from_utf8_lossy(&out.stderr);
    assert!(
        err.contains("error[E0024]"),
        "expected E0024 on stderr: {err}"
    );
}
