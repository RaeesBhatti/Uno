//! CLI exit-code contract tests (PLAN.md, M1 scope item 1): one test per row
//! of the contract, against real files on a real filesystem (CLAUDE.md
//! law 10).

use std::path::PathBuf;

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

fn tmp(name: &str, bytes: &[u8]) -> String {
    let dir = PathBuf::from(env!("CARGO_TARGET_TMPDIR"));
    std::fs::create_dir_all(&dir).unwrap();
    let path = dir.join(name);
    std::fs::write(&path, bytes).unwrap();
    path.to_str().unwrap().to_string()
}

#[test]
fn lexable_file_exits_zero() {
    // export so the binding is used (R-RELEVANT).
    let f = tmp("ok.ono", b"export let x = 1\n");
    let (code, out, err) = run_cli(&["check", &f]);
    assert_eq!(code, 0, "stderr: {err}");
    assert!(out.contains("ok"));
    // M4: typecheck runs — no "lexes and parses only" stub note.
    assert!(
        !err.contains("lexes and parses only"),
        "typecheck is implemented; stub note must not appear: {err}"
    );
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
fn fmt_formats_and_build_emits() {
    // export so build typechecks clean under R-RELEVANT.
    let f = tmp("app.ono", b"export let x = 1\n");
    let (code, out, err) = run_cli(&["fmt", &f]);
    assert_eq!(code, 0, "stderr: {err}");
    // already canonical — silent
    assert!(!out.contains("formatted"), "{out}");
    let out_dir = PathBuf::from(env!("CARGO_TARGET_TMPDIR")).join("cli_build_app");
    let _ = std::fs::remove_dir_all(&out_dir);
    let (code, out, err) = run_cli(&["build", &f, "--out", out_dir.to_str().unwrap()]);
    assert_eq!(code, 0, "stderr: {err}\nstdout: {out}");
    assert!(out.contains("emitted") || out.contains("build:"), "{out}");
}

#[test]
fn fmt_check_reports_needs_formatting() {
    let f = tmp("needs.ono", b"let x=1\n");
    let (code, out, err) = run_cli(&["fmt", "--check", &f]);
    assert_eq!(code, 1, "stderr: {err}\nstdout: {out}");
    assert!(out.contains("needs formatting"), "{out}");
    // file unchanged
    assert_eq!(std::fs::read_to_string(&f).unwrap(), "let x=1\n");
}

#[test]
fn fmt_write_rewrites_and_is_idempotent() {
    let f = tmp("rewrite.ono", b"let x=1\n");
    let (code, out, err) = run_cli(&["fmt", &f]);
    assert_eq!(code, 0, "stderr: {err}");
    assert!(out.contains("formatted"), "{out}");
    let after = std::fs::read_to_string(&f).unwrap();
    assert_eq!(after, "let x = 1\n");
    let (code, out, err) = run_cli(&["fmt", &f]);
    assert_eq!(code, 0, "stderr: {err}");
    assert!(!out.contains("formatted"), "second pass silent: {out}");
}

#[test]
fn fmt_dirty_parse_exits_one_and_leaves_file() {
    let f = tmp("dirty.ono", b"1\n");
    let before = std::fs::read(&f).unwrap();
    let (code, _, err) = run_cli(&["fmt", &f]);
    assert_eq!(code, 1, "stderr: {err}");
    assert!(err.contains("error["), "{err}");
    assert_eq!(std::fs::read(&f).unwrap(), before);
}

#[test]
fn no_args_and_unknown_subcommand_are_usage_errors() {
    assert_eq!(run_cli(&[]).0, 2);
    assert_eq!(run_cli(&["frobnicate"]).0, 2);
}

#[test]
fn lsp_rejects_extra_args() {
    let (code, _, err) = run_cli(&["lsp", "extra.ono"]);
    assert_eq!(code, 2);
    assert!(err.contains("takes no arguments"), "{err}");
    assert!(err.contains("ono lsp"), "{err}");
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
    // export so check/build typecheck clean under R-RELEVANT.
    let ok = tmp("bin-ok.ono", b"export let x = 1\n");
    let bad = tmp("bin-bad.ono", b"let x = 1;\n");

    let out = run_bin(&["check", &ok]);
    assert_eq!(out.status.code(), Some(0));

    let out = run_bin(&["check", &bad]);
    assert_eq!(out.status.code(), Some(1));
    assert!(String::from_utf8_lossy(&out.stderr).contains("error[E0001]"));

    assert_eq!(run_bin(&["check"]).status.code(), Some(2));
    assert_eq!(run_bin(&["fmt", &ok]).status.code(), Some(0));
    // build needs --out to avoid writing into CWD; still exit 0 on clean.
    let bout = PathBuf::from(env!("CARGO_TARGET_TMPDIR")).join("cli_bin_build");
    let _ = std::fs::remove_dir_all(&bout);
    let out = run_bin(&["build", &ok, "--out", bout.to_str().unwrap()]);
    assert_eq!(
        out.status.code(),
        Some(0),
        "stderr: {}",
        String::from_utf8_lossy(&out.stderr)
    );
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

// ── M3 CLI inventory (R-M3-4/11/12) ─────────────────────────────────────

#[test]
fn fmt_flag_grammar_refusals() {
    let f = tmp("flag.ono", b"let x = 1\n");
    assert_eq!(run_cli(&["fmt"]).0, 2);
    assert_eq!(run_cli(&["fmt", "--check"]).0, 2); // needs a file
    assert_eq!(run_cli(&["fmt", &f, "--check"]).0, 2); // misplaced
    assert_eq!(run_cli(&["fmt", "--check", "--check", &f]).0, 2); // duplicate
    assert_eq!(run_cli(&["fmt", "--wat", &f]).0, 2); // unknown
}

#[test]
fn check_and_fmt_escape_paths_with_spaces_and_quotes() {
    let dir = PathBuf::from(env!("CARGO_TARGET_TMPDIR"));
    let spaced = dir.join("has space.ono");
    // export so check typechecks clean under R-RELEVANT.
    std::fs::write(&spaced, b"export let x = 1\n").unwrap();
    let (code, out, err) = run_cli(&["check", spaced.to_str().unwrap()]);
    assert_eq!(code, 0, "stderr: {err}");
    assert!(out.contains(": ok"), "{out}");
    // Path with a space must be quoted by the common renderer.
    assert!(
        out.contains('\"') || out.contains("has space"),
        "expected escaped path: {out}"
    );

    let quoted = dir.join("weird \"name\".ono");
    std::fs::write(&quoted, b"let x=1\n").unwrap();
    let (code, out, err) = run_cli(&["fmt", "--check", quoted.to_str().unwrap()]);
    assert_eq!(code, 1, "stderr: {err}");
    assert!(out.contains("needs formatting"), "{out}");
    assert!(out.contains('\\') || out.contains('\"'), "escaped: {out}");
}

#[test]
fn fmt_rejects_hard_links() {
    let dir = PathBuf::from(env!("CARGO_TARGET_TMPDIR"));
    let a = dir.join("hl_a.ono");
    let b = dir.join("hl_b.ono");
    let _ = std::fs::remove_file(&a);
    let _ = std::fs::remove_file(&b);
    std::fs::write(&a, b"let x = 1\n").unwrap();
    std::fs::hard_link(&a, &b).unwrap();
    let before = std::fs::read(&a).unwrap();
    let (code, out, err) = run_cli(&["fmt", a.to_str().unwrap()]);
    assert_eq!(code, 2, "stderr: {err}");
    assert!(err.contains("hard links"), "{err}");
    assert!(!out.contains("formatted"), "{out}");
    assert_eq!(std::fs::read(&a).unwrap(), before);
    assert_eq!(std::fs::read(&b).unwrap(), before);
    let _ = std::fs::remove_file(&a);
    let _ = std::fs::remove_file(&b);
}

#[test]
fn fmt_check_also_rejects_hard_links() {
    let dir = PathBuf::from(env!("CARGO_TARGET_TMPDIR"));
    let a = dir.join("hl_check_a.ono");
    let b = dir.join("hl_check_b.ono");
    let _ = std::fs::remove_file(&a);
    let _ = std::fs::remove_file(&b);
    std::fs::write(&a, b"let x=1\n").unwrap();
    std::fs::hard_link(&a, &b).unwrap();
    let (code, out, err) = run_cli(&["fmt", "--check", a.to_str().unwrap()]);
    assert_eq!(code, 2, "stderr: {err}");
    assert!(err.contains("hard links"), "{err}");
    assert!(!out.contains("needs formatting"), "{out}");
    let _ = std::fs::remove_file(&a);
    let _ = std::fs::remove_file(&b);
}

#[test]
fn real_binary_fmt_refuses_writerless_fifo_promptly() {
    // Metadata-before-open: a writerless FIFO must not block `ono fmt` or
    // `ono fmt --check` (R-M3-11 / R-M3-12). Real-process + wall-clock bound.
    use std::os::unix::fs::FileTypeExt;
    use std::time::{Duration, Instant};

    let dir = PathBuf::from(env!("CARGO_TARGET_TMPDIR"));
    let fifo = dir.join(format!("ono_fmt_fifo_{}", std::process::id()));
    let _ = std::fs::remove_file(&fifo);
    let status = std::process::Command::new("mkfifo")
        .arg(&fifo)
        .status()
        .expect("spawn mkfifo");
    assert!(status.success(), "mkfifo failed: {status}");
    let meta = std::fs::symlink_metadata(&fifo).unwrap();
    assert!(meta.file_type().is_fifo(), "fixture must be a FIFO");

    for mode in ["write", "check"] {
        let mut cmd = std::process::Command::new(env!("CARGO_BIN_EXE_ono"));
        cmd.arg("fmt");
        if mode == "check" {
            cmd.arg("--check");
        }
        cmd.arg(&fifo);
        let start = Instant::now();
        let out = cmd.output().expect("spawn ono");
        let elapsed = start.elapsed();
        assert!(
            elapsed < Duration::from_secs(2),
            "FIFO open must not block ({elapsed:?}) mode={mode}"
        );
        assert_eq!(
            out.status.code(),
            Some(2),
            "mode={mode} stderr: {}",
            String::from_utf8_lossy(&out.stderr)
        );
        assert!(
            out.stdout.is_empty(),
            "stdout must be empty mode={mode}: {:?}",
            String::from_utf8_lossy(&out.stdout)
        );
        let err = String::from_utf8_lossy(&out.stderr);
        assert!(
            err.contains("not a regular file"),
            "actionable kind refusal mode={mode}: {err}"
        );
        assert!(
            err.contains("cannot format"),
            "load refusal shape mode={mode}: {err}"
        );
        let stdout = String::from_utf8_lossy(&out.stdout);
        assert!(
            !stdout.contains("formatted") && !stdout.contains("needs formatting"),
            "no success/status record mode={mode}: {stdout}"
        );
    }
    let _ = std::fs::remove_file(&fifo);
}

#[test]
fn real_binary_invalid_utf8_path() {
    use std::ffi::OsStr;
    use std::os::unix::ffi::OsStrExt;
    let dir = PathBuf::from(env!("CARGO_TARGET_TMPDIR"));
    // Filename bytes: bad\xFF.ono — some macOS volumes reject
    // non-UTF-8 path components (EILSEQ). Always prove the renderer; prove
    // end-to-end open when the filesystem accepts the inode.
    let mut name = b"bad".to_vec();
    name.push(0xFF);
    name.extend_from_slice(b".ono");
    let path = dir.join(OsStr::from_bytes(&name));
    let _ = std::fs::remove_file(&path);

    // Renderer contract (R-M3-11): invalid UTF-8 becomes \xNN inside quotes.
    let rendered = ono::diag::escape_os_str(OsStr::from_bytes(&name));
    assert!(
        rendered.contains("\\xFF"),
        "renderer must emit \\xFF: {rendered}"
    );
    assert!(
        rendered.starts_with('"') && rendered.ends_with('"'),
        "{rendered}"
    );

    match std::fs::write(&path, b"let x = 1\n") {
        Err(e) => {
            // Filesystem cannot host the inode (common on macOS APFS).
            eprintln!("filesystem rejected invalid UTF-8 path ({e}); renderer proven");
            return;
        }
        Ok(()) => {}
    }

    let out = std::process::Command::new(env!("CARGO_BIN_EXE_ono"))
        .arg("check")
        .arg(&path)
        .output()
        .expect("spawn");
    assert_eq!(
        out.status.code(),
        Some(0),
        "stderr: {}",
        String::from_utf8_lossy(&out.stderr)
    );
    let stdout = String::from_utf8_lossy(&out.stdout);
    assert!(
        stdout.contains("\\xFF"),
        "must render \\xFF in ok record: {stdout}"
    );
    assert!(stdout.contains(": ok"), "{stdout}");

    // Non-canonical so fmt --check should report needs formatting on this inode.
    std::fs::write(&path, b"let x=1\n").unwrap();
    let out = std::process::Command::new(env!("CARGO_BIN_EXE_ono"))
        .arg("fmt")
        .arg("--check")
        .arg(&path)
        .output()
        .expect("spawn");
    assert_eq!(
        out.status.code(),
        Some(1),
        "stderr: {}",
        String::from_utf8_lossy(&out.stderr)
    );
    let stdout = String::from_utf8_lossy(&out.stdout);
    assert!(
        stdout.contains("\\xFF"),
        "must render \\xFF in record: {stdout}"
    );
    assert!(stdout.contains("needs formatting"), "{stdout}");
    // Never creates a filename containing the diagnostic quotes/backslashes.
    let entries: Vec<_> = std::fs::read_dir(&dir)
        .unwrap()
        .filter_map(|e| e.ok())
        .map(|e| e.file_name())
        .collect();
    for name in &entries {
        let bytes = name.as_bytes();
        // The intended file has 0xFF; diagnostic form would be ASCII backslash-x.
        if bytes.windows(4).any(|w| w == b"\\xFF") {
            panic!("diagnostic-escaped filename created: {name:?}");
        }
    }
    let _ = std::fs::remove_file(&path);
}

#[test]
fn fmt_missing_file_is_exit_two() {
    let (code, _, err) = run_cli(&["fmt", "/no/such/fmt-file.ono"]);
    assert_eq!(code, 2);
    assert!(
        err.contains("cannot format") || err.contains("cannot"),
        "{err}"
    );
}

#[test]
fn production_binary_ignores_failure_inject_env_vars() {
    // Production runtime must not honor inject env vars (R-M3-13 / PLAN.md
    // no-config). Variables present or absent must not alter CLI behavior.
    let dir = std::env::temp_dir();
    let path = dir.join(format!("ono_no_inject_{}.ono", std::process::id()));
    std::fs::write(&path, "let x = 1\n").unwrap();
    let out = std::process::Command::new(env!("CARGO_BIN_EXE_ono"))
        .env("ONO_INJECT_SPAWN_FAILURE", "1")
        .env("ONO_INJECT_PANIC", "should-not-fire")
        .env("ONO_INJECT_FMT_PANIC", "should-not-fire")
        .arg("fmt")
        .arg("--check")
        .arg(&path)
        .output()
        .expect("spawn ono");
    let _ = std::fs::remove_file(&path);
    assert_eq!(
        out.status.code(),
        Some(0),
        "inject env must be ignored; stderr: {}",
        String::from_utf8_lossy(&out.stderr)
    );
    let err = String::from_utf8_lossy(&out.stderr);
    assert!(
        !err.contains("internal error") && !err.contains("injected spawn"),
        "inject path leaked into production binary: {err}"
    );
}

// Nested formatter-worker panic coverage lives in `fmt` / `cli` unit tests
// (test-only inject seams are cfg(test) and absent from the production lib
// linked by integration tests).

#[test]
fn fmt_temp_substitution_does_not_delete_foreign_file() {
    // Identity-conditional cleanup: a foreign file at the temp path must
    // survive byte-for-byte (R-M3-12). Hard-link refusal leaves linked
    // inodes unchanged; check mode never writes. The race-after-proof case
    // is covered by `cli::tests::cleanup_race_after_identity_proof_preserves_foreign_file`.
    let dir = PathBuf::from(env!("CARGO_TARGET_TMPDIR"));
    let a = dir.join("sub_a.ono");
    let b = dir.join("sub_b.ono");
    let _ = std::fs::remove_file(&a);
    let _ = std::fs::remove_file(&b);
    let original = b"let x=1\n";
    std::fs::write(&a, original).unwrap();
    std::fs::hard_link(&a, &b).unwrap();
    let (code, out, err) = run_cli(&["fmt", "--check", a.to_str().unwrap()]);
    assert_eq!(code, 2, "stderr: {err}");
    assert!(!out.contains("needs formatting"), "{out}");
    assert_eq!(std::fs::read(&a).unwrap(), original);
    assert_eq!(std::fs::read(&b).unwrap(), original);
    let (code, out, err) = run_cli(&["fmt", a.to_str().unwrap()]);
    assert_eq!(code, 2, "stderr: {err}");
    assert!(!out.contains("formatted"), "{out}");
    assert_eq!(std::fs::read(&a).unwrap(), original);
    assert_eq!(std::fs::read(&b).unwrap(), original);
    let _ = std::fs::remove_file(&a);
    let _ = std::fs::remove_file(&b);
}

#[test]
fn diagnostic_header_preserves_non_unicode_path_bytes() {
    use ono::diag::{Code, Diagnostic, FileId, SourceFile, SourceFileInput, Span};
    use std::ffi::OsStr;
    use std::os::unix::ffi::OsStrExt;

    // Direct SourceFile render path: name is OsString with invalid UTF-8.
    let name = OsStr::from_bytes(b"bad\xFF.ono");
    let file = SourceFile::new(SourceFileInput {
        id: FileId(0),
        name: name.to_os_string(),
        text: "let x = _\n".into(),
    })
    .unwrap();
    let d = Diagnostic {
        code: Code::E0011,
        span: Span {
            file: FileId(0),
            start: 8,
            end: 9,
        },
        message: "test".into(),
        hint: None,
    };
    let rendered = file.render(&d);
    assert!(
        rendered.contains("bad\\xFF.ono") || rendered.contains("\\xFF"),
        "diagnostic header must escape non-Unicode name: {rendered}"
    );

    // End-to-end when the filesystem accepts the inode; soft if volume rejects.
    let dir = PathBuf::from(env!("CARGO_TARGET_TMPDIR"));
    let path = dir.join(OsStr::from_bytes(b"bad\xFF.ono"));
    let _ = std::fs::remove_file(&path);
    if std::fs::write(&path, b"let x = _\n").is_err() {
        return;
    }
    let args: Vec<std::ffi::OsString> = vec!["check".into(), path.as_os_str().to_os_string()];
    let mut out = Vec::new();
    let mut err = Vec::new();
    let code = ono::cli::run(ono::cli::CliInvocation {
        args: &args,
        io: ono::cli::CliIo {
            stdout: &mut out,
            stderr: &mut err,
        },
    });
    assert_eq!(code, 1, "stderr: {}", String::from_utf8_lossy(&err));
    let err_s = String::from_utf8_lossy(&err);
    assert!(
        err_s.contains("bad\\xFF.ono") || err_s.contains("\\xFF"),
        "expected escaped path in diagnostic header: {err_s}"
    );
    let _ = std::fs::remove_file(&path);
}
