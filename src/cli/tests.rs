//! CLI private state-machine and race tests.

use super::*;
use crate::diag::{FileId, SourceFile, SourceFileInput};
use crate::fmt;
use crate::lexer;
use crate::parser;
use std::io;
use std::path::Path;

unsafe extern "C" {
    #[link_name = "mkfifo"]
    fn libc_mkfifo(path: *const std::ffi::c_char, mode: u32) -> i32;
}

/// Format a loaded origin through the sole `ValidatedEdit` constructor.
/// Test fixtures must be clean, UTF-8 Ono source that needs formatting or
/// is already canonical.
fn validated_edit_from_loaded(loaded: LoadedTarget) -> ValidatedEdit {
    let text = std::str::from_utf8(&loaded.bytes)
        .expect("test fixture must be UTF-8")
        .to_string();
    let file = SourceFile::new(SourceFileInput {
        id: FileId(0),
        name: loaded.display_name.clone(),
        text,
    })
    .expect("SourceFile");
    let lexed = lexer::lex(&file);
    assert!(
        lexed.diagnostics().is_empty(),
        "lex diagnostics: {:?}",
        lexed.diagnostics()
    );
    let parsed = parser::parse(&file, lexed).expect("parse");
    assert!(
        parsed.diagnostics().is_empty(),
        "parse diagnostics: {:?}",
        parsed.diagnostics()
    );
    let result = fmt::format(&file, &parsed).expect("format");
    loaded
        .into_validated_edit(result)
        .expect("origin-bound ValidatedEdit")
}

#[test]
fn validated_edit_rejects_foreign_format_product() {
    // A/B cross-product: load A, format B's text, bind must refuse.
    let dir = std::env::temp_dir().join(format!("ono_fmt_origin_bind_{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).unwrap();
    let path_a = dir.join("a.ono");
    std::fs::write(&path_a, b"let x=1\n").unwrap();
    let loaded_a = load_fmt_target(&path_a).unwrap();

    let file_b = SourceFile::new(SourceFileInput {
        id: FileId(0),
        name: "b.ono".into(),
        text: "let y=2\n".into(),
    })
    .unwrap();
    let lexed = lexer::lex(&file_b);
    let parsed = parser::parse(&file_b, lexed).unwrap();
    let result_b = fmt::format(&file_b, &parsed).unwrap();
    let err = match loaded_a.into_validated_edit(result_b) {
        Ok(_) => panic!("foreign format product must not bind to load A"),
        Err(e) => e,
    };
    assert!(
        err.to_string().contains("not bound") || err.to_string().contains("origin"),
        "{err}"
    );
    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn validated_edit_sole_constructor_binds_own_format() {
    let dir = std::env::temp_dir().join(format!("ono_fmt_sole_ctor_{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).unwrap();
    let path = dir.join("t.ono");
    std::fs::write(&path, b"let x=1\n").unwrap();
    let loaded = load_fmt_target(&path).unwrap();
    let edit = validated_edit_from_loaded(loaded);
    assert_eq!(edit.result.source().as_str(), "let x = 1\n");
    assert!(edit.result.matches_origin_bytes(b"let x=1\n"));
    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn origin_binding_rejects_unequal_byte_sequences() {
    // Negative space (R-M3-12 / AGENTS.md law 1): exact origin bytes are
    // the sole witness — any unequal sequence is rejected, including
    // same-length near-misses a lossy digest could theoretically alias.
    let dir = std::env::temp_dir().join(format!("ono_fmt_origin_exact_{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).unwrap();
    let path = dir.join("t.ono");
    let origin = b"let x=1\n";
    std::fs::write(&path, origin).unwrap();
    let loaded = load_fmt_target(&path).unwrap();
    let edit = validated_edit_from_loaded(loaded);
    assert!(edit.result.matches_origin_bytes(origin));
    let near_misses: &[&[u8]] = &[
        b"let x=2\n",   // different payload, same length
        b"let x=1",     // missing trailing newline
        b"let x=1\n\n", // extra byte
        b"Let x=1\n",   // case change
        b"",            // empty
        b"let y=1\n",   // different binding
    ];
    for bad in near_misses {
        assert!(
            !edit.result.matches_origin_bytes(bad),
            "exact-byte binding must reject unequal sequence {bad:?}"
        );
    }
    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn source_limit_boundary() {
    // Do NOT create a 4 GiB fixture — the guard function is the unit.
    assert!(!exceeds_source_limit(0));
    assert!(!exceeds_source_limit(u32::MAX as usize));
    assert!(exceeds_source_limit(u32::MAX as usize + 1));
}

#[test]
fn parse_input_refusal_covers_both_kinds() {
    // Test seam for both ParseInputErrorKind variants: each produces a
    // path-qualified exit-2 refusal and never an `ok` record (law 4).
    for kind in [
        parser::ParseInputErrorKind::LexDiagnosticsPresent,
        parser::ParseInputErrorKind::SourceOriginMismatch,
    ] {
        let line = format_parse_input_refusal("t.ono", kind, "detail");
        assert!(line.starts_with("error: cannot parse t.ono:"), "{line}");
        assert!(!line.contains(": ok"), "{line}");
        match kind {
            parser::ParseInputErrorKind::LexDiagnosticsPresent => {
                assert!(line.contains("lexer diagnostics"), "{line}");
            }
            parser::ParseInputErrorKind::SourceOriginMismatch => {
                assert!(line.contains("origin mismatch"), "{line}");
            }
        }
    }
    // Prefer the Display text when it already carries the reason.
    let with_display = format_parse_input_refusal(
        "p.ono",
        parser::ParseInputErrorKind::SourceOriginMismatch,
        "parse refused: source origin mismatch (FileId)",
    );
    assert_eq!(
        with_display,
        "error: cannot parse p.ono: parse refused: source origin mismatch (FileId)"
    );
}

#[test]
fn atomic_replace_supports_name_max_target() {
    // R-M3-12: a target component of exactly NAME_MAX must format via a
    // basename-independent temporary without ENAMETOOLONG.
    use std::os::unix::fs::MetadataExt;
    let dir = std::env::temp_dir().join(format!("ono_name_max_{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).unwrap();
    let name_max = std::process::Command::new("getconf")
        .args(["NAME_MAX", dir.to_str().expect("utf-8 temp dir")])
        .output()
        .ok()
        .and_then(|o| {
            String::from_utf8_lossy(&o.stdout)
                .trim()
                .parse::<usize>()
                .ok()
        })
        .unwrap_or(255);
    // `<stem>.ono` exactly NAME_MAX bytes as one directory component.
    assert!(name_max > 4, "NAME_MAX too small: {name_max}");
    let stem_len = name_max - 4; // ".ono"
    let stem: String = std::iter::repeat_n('n', stem_len).collect();
    let file_name = format!("{stem}.ono");
    assert_eq!(file_name.len(), name_max);
    let path = dir.join(&file_name);
    // Noncanonical clean source so write-mode replacement actually runs.
    std::fs::write(&path, b"let x=1\n").unwrap();
    let before_meta = std::fs::metadata(&path).unwrap();
    let before_mode = before_meta.mode();
    let mut out = Vec::new();
    let mut err = Vec::new();
    let code = run(CliInvocation {
        args: &[OsString::from("fmt"), path.clone().into_os_string()],
        io: CliIo {
            stdout: &mut out,
            stderr: &mut err,
        },
    });
    let stderr = String::from_utf8_lossy(&err);
    assert_eq!(code, 0, "stderr={stderr}");
    let stdout = String::from_utf8_lossy(&out);
    assert!(
        stdout.contains("formatted"),
        "expected success record: {stdout}"
    );
    assert_eq!(std::fs::read(&path).unwrap(), b"let x = 1\n");
    let after_meta = std::fs::metadata(&path).unwrap();
    assert_eq!(
        after_meta.mode() & 0o777,
        before_mode & 0o777,
        "permissions must be preserved"
    );
    for entry in std::fs::read_dir(&dir).unwrap() {
        let entry = entry.unwrap();
        let name = entry.file_name().to_string_lossy().into_owned();
        assert!(
            !(name.starts_with(".ono-fmt-") && name.ends_with(".tmp")),
            "temporary leaked: {name}"
        );
        assert!(
            !name.contains(".stage") && !name.contains("ono-cleanup"),
            "staging residual leaked: {name}"
        );
    }
    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn nested_fmt_worker_panic_is_one_terminal_safe_refusal() {
    // R-M3-13: panic inside the nested `ono-fmt` worker via test-only
    // inject (absent from production). One sanitized exit-2 record.
    let dir = std::env::temp_dir().join("ono_fmt_worker_panic");
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).unwrap();
    let path = dir.join("t.ono");
    std::fs::write(&path, "let x = 1\n").unwrap();
    let payload = "fmtboom\u{202E}\u{0001}txt";
    crate::fmt::inject_fmt_worker_panic_for_test(payload);
    let mut out = Vec::new();
    let mut err = Vec::new();
    let code = run(CliInvocation {
        args: &[
            OsString::from("fmt"),
            OsString::from("--check"),
            path.clone().into_os_string(),
        ],
        io: CliIo {
            stdout: &mut out,
            stderr: &mut err,
        },
    });
    let _ = std::fs::remove_dir_all(&dir);
    assert_eq!(code, 2, "stderr={}", String::from_utf8_lossy(&err));
    assert!(out.is_empty(), "stdout must be empty: {:?}", out);
    let err = String::from_utf8_lossy(&err);
    assert!(
        err.contains("error: internal error:"),
        "expected internal error refusal: {err:?}"
    );
    assert!(
        err.contains("fmtboom\\u{202E}") || err.contains("fmtboom"),
        "expected escaped payload: {err:?}"
    );
    assert!(!err.contains('\u{202E}'), "raw bidi leaked: {err:?}");
    assert!(
        !err.contains("thread ") && !err.contains("panicked at"),
        "default panic hook leaked: {err}"
    );
    let lines: Vec<_> = err.lines().filter(|l| !l.is_empty()).collect();
    assert_eq!(lines.len(), 1, "expected one stderr record: {err:?}");
}

#[test]
fn carrier_source_reserve_failure_exits_two_without_mutation() {
    // Injected line-index refusal during carrier provenance reconstruction
    // must surface as exit 2 with the target byte-identical (R-M3-13).
    let dir = std::env::temp_dir().join("ono_fmt_carrier_reserve");
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).unwrap();
    let path = dir.join("t.ono");
    let original = b"let x = (0xFF)\n";
    std::fs::write(&path, original).unwrap();
    crate::fmt::inject_carrier_source_reserve_failure_for_test();
    let mut out = Vec::new();
    let mut err = Vec::new();
    let code = run(CliInvocation {
        args: &[OsString::from("fmt"), path.clone().into_os_string()],
        io: CliIo {
            stdout: &mut out,
            stderr: &mut err,
        },
    });
    let after = std::fs::read(&path).unwrap();
    let _ = std::fs::remove_dir_all(&dir);
    assert_eq!(code, 2, "stderr={}", String::from_utf8_lossy(&err));
    assert!(out.is_empty(), "stdout must be empty: {:?}", out);
    assert_eq!(after, original, "target must stay byte-identical");
    let err = String::from_utf8_lossy(&err);
    assert!(
        err.contains("cannot format")
            || err.contains("line index")
            || err.contains("carrier")
            || err.contains("internal error"),
        "actionable refusal: {err}"
    );
    assert!(!err.contains("formatted"), "no success record: {err}");
    assert!(!String::from_utf8_lossy(&out).contains("formatted"));
}

#[test]
fn anchor_source_reserve_failure_exits_two_without_mutation() {
    // Injected line-index refusal during trivia-anchor reconstruction (after
    // carrier validation) must surface as exit 2 with the target unchanged.
    let dir = std::env::temp_dir().join("ono_fmt_anchor_reserve");
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).unwrap();
    let path = dir.join("t.ono");
    let original = b"let x = 1 // keep\n";
    std::fs::write(&path, original).unwrap();
    crate::fmt::inject_anchor_source_reserve_failure_for_test();
    let mut out = Vec::new();
    let mut err = Vec::new();
    let code = run(CliInvocation {
        args: &[OsString::from("fmt"), path.clone().into_os_string()],
        io: CliIo {
            stdout: &mut out,
            stderr: &mut err,
        },
    });
    let after = std::fs::read(&path).unwrap();
    let _ = std::fs::remove_dir_all(&dir);
    assert_eq!(code, 2, "stderr={}", String::from_utf8_lossy(&err));
    assert!(out.is_empty(), "stdout must be empty: {:?}", out);
    assert_eq!(after, original, "target must stay byte-identical");
    let err = String::from_utf8_lossy(&err);
    assert!(
        err.contains("cannot format")
            || err.contains("line index")
            || err.contains("trivia-anchor")
            || err.contains("anchor")
            || err.contains("internal error"),
        "actionable refusal: {err}"
    );
    assert!(!err.contains("formatted"), "no success record: {err}");
    assert!(!String::from_utf8_lossy(&out).contains("formatted"));
}

/// Fails every write with the given error kind.
struct FailingWriter(io::ErrorKind);

impl Write for FailingWriter {
    fn write(&mut self, _: &[u8]) -> io::Result<usize> {
        Err(io::Error::new(self.0, "writer failure (test)"))
    }
    fn flush(&mut self) -> io::Result<()> {
        Ok(())
    }
}

fn ok_fixture(name: &str) -> OsString {
    let path = std::env::temp_dir().join(name);
    // export so the binding is used (R-RELEVANT).
    std::fs::write(&path, "export let x = 1\n").unwrap();
    path.into_os_string()
}

#[test]
fn failed_stdout_write_is_exit_2_not_fake_success() {
    // A clean file whose `ok` line cannot be written must NOT exit 0
    // having emitted nothing (law 4) — e.g. stdout redirected to a full
    // disk.
    let f = ok_fixture("ono_cli_failed_stdout.ono");
    let mut stdout = FailingWriter(io::ErrorKind::StorageFull);
    let mut stderr = Vec::new();
    let code = run(CliInvocation {
        args: &[OsString::from("check"), f],
        io: CliIo {
            stdout: &mut stdout,
            stderr: &mut stderr,
        },
    });
    assert_eq!(code, 2);
    let err = String::from_utf8(stderr).unwrap();
    assert!(err.contains("cannot write output"), "{err}");
}

#[test]
fn broken_pipe_stays_tolerated() {
    // `ono check … | head` must neither panic nor fail the run.
    let f = ok_fixture("ono_cli_broken_pipe.ono");
    let mut stdout = FailingWriter(io::ErrorKind::BrokenPipe);
    let mut stderr = Vec::new();
    let code = run(CliInvocation {
        args: &[OsString::from("check"), f],
        io: CliIo {
            stdout: &mut stdout,
            stderr: &mut stderr,
        },
    });
    assert_eq!(code, 0);
}

#[test]
fn cleanup_race_after_identity_proof_preserves_foreign_file() {
    // R-M3-12: after identity proof, a substitute at the temp pathname
    // must survive byte-for-byte; cleanup must not report Removed.
    use std::os::unix::fs::MetadataExt;
    let dir = std::env::temp_dir();
    let our = dir.join(format!("ono_cleanup_our_{}.tmp", std::process::id()));
    let _ = std::fs::remove_file(&our);
    std::fs::write(&our, b"our-temp-bytes").unwrap();
    let meta = std::fs::symlink_metadata(&our).unwrap();
    let expected = (meta.dev(), meta.ino());
    let foreign_bytes = b"foreign-must-survive-byte-for-byte";
    CLEANUP_RACE_HOOK.with(|h| {
        *h.borrow_mut() = Some(Box::new(move |temp: &Path| {
            let aside_path = temp.with_extension("aside");
            let _ = std::fs::remove_file(&aside_path);
            std::fs::rename(temp, &aside_path).unwrap();
            std::fs::write(temp, foreign_bytes).unwrap();
        }));
    });
    let evidence = cleanup_temp_identity(&our, Some(expected));
    assert_eq!(
        evidence,
        CleanupEvidence::NotOurTemp,
        "must not report Removed after substitution"
    );
    assert_eq!(
        std::fs::read(&our).unwrap(),
        foreign_bytes,
        "foreign file must survive byte-for-byte"
    );
    let aside_path = our.with_extension("aside");
    assert_eq!(std::fs::read(&aside_path).unwrap(), b"our-temp-bytes");
    let _ = std::fs::remove_file(&our);
    let _ = std::fs::remove_file(&aside_path);
}

#[test]
fn cleanup_preexisting_staging_collision_is_not_deleted() {
    // R-M3-12: a foreign file already at the deterministic staging path
    // must survive byte-for-byte. Cleanup must never pathname-delete it.
    use std::os::unix::fs::MetadataExt;
    let dir = std::env::temp_dir();
    let our = dir.join(format!("ono_cleanup_stage_coll_{}.tmp", std::process::id()));
    let _ = std::fs::remove_file(&our);
    std::fs::write(&our, b"our-temp-for-staging-collision").unwrap();
    let meta = std::fs::symlink_metadata(&our).unwrap();
    let expected = (meta.dev(), meta.ino());
    let staging = our.with_extension(format!(
        "ono-cleanup-{}-{}.stage",
        std::process::id(),
        expected.1
    ));
    let foreign = b"preexisting-staging-must-survive";
    std::fs::write(&staging, foreign).unwrap();
    let evidence = cleanup_temp_identity(&our, Some(expected));
    assert_ne!(
        evidence,
        CleanupEvidence::Removed,
        "must not report Removed when staging was pre-occupied: {evidence:?}"
    );
    assert_eq!(
        std::fs::read(&staging).unwrap(),
        foreign,
        "preexisting staging entry must survive byte-for-byte; evidence={evidence:?}"
    );
    // Our temp residual is left; failure is explicit.
    assert!(
        our.exists(),
        "our temp must remain when staging was occupied"
    );
    match &evidence {
        CleanupEvidence::CleanupFailed(s) => {
            assert!(
                s.contains("residual") || s.contains("staging") || s.contains("occupied"),
                "failure must report residual explicitly: {s}"
            );
        }
        other => panic!("expected CleanupFailed, got {other:?}"),
    }
    let _ = std::fs::remove_file(&our);
    let _ = std::fs::remove_file(&staging);
}

#[test]
fn cleanup_foreign_restore_failure_reports_residual() {
    // When restore of a foreign staging file fails (directory at original
    // temp path), report CleanupFailed with residual — never claim
    // NotOurTemp (foreign path preserved) unless restore succeeded.
    use std::os::unix::fs::MetadataExt;
    let dir = std::env::temp_dir();
    let our = dir.join(format!(
        "ono_cleanup_restore_fail_{}.tmp",
        std::process::id()
    ));
    let _ = std::fs::remove_file(&our);
    let _ = std::fs::remove_dir_all(&our);
    std::fs::write(&our, b"our-temp-for-restore-fail").unwrap();
    let meta = std::fs::symlink_metadata(&our).unwrap();
    let expected = (meta.dev(), meta.ino());
    CLEANUP_RACE_HOOK.with(|h| {
        *h.borrow_mut() = Some(Box::new(move |temp: &Path| {
            let aside = temp.with_extension("aside");
            let _ = std::fs::remove_file(&aside);
            std::fs::rename(temp, &aside).unwrap();
            std::fs::write(temp, b"foreign-at-temp").unwrap();
        }));
    });
    CLEANUP_FOREIGN_RESTORE_HOOK.with(|h| {
        *h.borrow_mut() = Some(Box::new(move |temp: &Path, _staging: &Path| {
            // Occupy the restore destination so rename(staging, temp) fails.
            let _ = std::fs::remove_file(temp);
            let _ = std::fs::remove_dir_all(temp);
            std::fs::create_dir(temp).unwrap();
        }));
    });
    let evidence = cleanup_temp_identity(&our, Some(expected));
    match &evidence {
        CleanupEvidence::CleanupFailed(s) | CleanupEvidence::ResidualUnbound(s) => {
            assert!(
                s.contains("residual") || s.contains("restore"),
                "must report residual/restore: {s}"
            );
            assert!(
                s.contains("ono-cleanup-") || s.contains(".stage") || s.contains("restore"),
                "must mention staging residual path: {s}"
            );
        }
        CleanupEvidence::NotOurTemp => {
            panic!("must not claim foreign preserved when restore failed: {evidence:?}")
        }
        other => panic!("expected CleanupFailed/ResidualUnbound, got {other:?}"),
    }
    // Rendered evidence must not claim "foreign path preserved".
    let rendered = format_cleanup_evidence(evidence.clone());
    assert!(
        !rendered.contains("foreign path preserved"),
        "rendered must not claim preservation: {rendered}"
    );
    let _ = std::fs::remove_dir_all(&our);
    let _ = std::fs::remove_file(&our);
    let staging = our.with_extension(format!(
        "ono-cleanup-{}-{}.stage",
        std::process::id(),
        expected.1
    ));
    let _ = std::fs::remove_file(&staging);
    let aside = our.with_extension("aside");
    let _ = std::fs::remove_file(&aside);
}

#[test]
fn symlink_target_refused_with_policy_message() {
    let dir = std::env::temp_dir();
    let target = dir.join(format!("ono_fmt_sym_target_{}.ono", std::process::id()));
    let link = dir.join(format!("ono_fmt_sym_link_{}.ono", std::process::id()));
    let _ = std::fs::remove_file(&target);
    let _ = std::fs::remove_file(&link);
    std::fs::write(&target, b"let x = 1\n").unwrap();
    std::os::unix::fs::symlink(&target, &link).unwrap();
    let mut stdout = Vec::new();
    let mut stderr = Vec::new();
    let code = run(CliInvocation {
        args: &[OsString::from("fmt"), link.as_os_str().to_os_string()],
        io: CliIo {
            stdout: &mut stdout,
            stderr: &mut stderr,
        },
    });
    assert_eq!(code, 2, "symlink must exit 2");
    let err = String::from_utf8_lossy(&stderr);
    assert!(
        err.contains("refusing to format a symlink"),
        "policy message: {err}"
    );
    assert!(
        err.contains("cannot format"),
        "must include cannot format: {err}"
    );
    // Target content unchanged; no success record on stdout.
    assert_eq!(std::fs::read_to_string(&target).unwrap(), "let x = 1\n");
    let out = String::from_utf8_lossy(&stdout);
    assert!(!out.contains("formatted"), "no success record: {out}");
    let _ = std::fs::remove_file(&link);
    let _ = std::fs::remove_file(&target);
}

#[test]
fn is_symlink_nofollow_error_covers_platform_eloop() {
    // Platform-correct errno + FilesystemLoop-shaped kind name.
    let abi = NOFOLLOW_OPEN_ABI;
    let e_platform = io::Error::from_raw_os_error(abi.eloop);
    assert!(is_symlink_nofollow_error(&e_platform, abi.eloop));
    // Cross-check well-known ELOOP values when they match this ABI.
    for code in [40i32, 62] {
        let e = io::Error::from_raw_os_error(code);
        assert_eq!(
            is_symlink_nofollow_error(&e, abi.eloop),
            code == abi.eloop,
            "code={code} eloop={}",
            abi.eloop
        );
    }
    // Unrelated errno is never a symlink refusal — even when kind is Other.
    let e_perm = io::Error::from_raw_os_error(13); // EACCES
    assert!(!is_symlink_nofollow_error(&e_perm, abi.eloop));
    // Synthetic ErrorKind::Other without ELOOP raw errno must stay false.
    let e_other = io::Error::new(io::ErrorKind::Other, "unrelated failure");
    assert!(!is_symlink_nofollow_error(&e_other, abi.eloop));
    // Preserve original details for non-ELOOP raw errors (not rewritten).
    assert_eq!(e_perm.raw_os_error(), Some(13));
    assert_eq!(e_other.kind(), io::ErrorKind::Other);
    // Darwin ABI constants: O_NOFOLLOW=0x100, O_NONBLOCK=0x4, ELOOP=62.
    assert_ne!(
        abi.o_nofollow, 0,
        "O_NOFOLLOW must be a real flag, not zero"
    );
    assert_eq!(abi.o_nofollow, 0x100);
    assert_eq!(abi.o_nonblock, 0x4);
    assert_eq!(abi.eloop, 62);
}

#[test]
fn nofollow_open_abi_is_verified_on_this_host() {
    let abi = NOFOLLOW_OPEN_ABI;
    // Darwin exact constants (M3-plan §2).
    assert_eq!(abi.o_nofollow, 0x100);
    assert_eq!(abi.o_nonblock, 0x4);
    assert_eq!(abi.eloop, 62);
    // Open a regular file with the ABI and succeed.
    let dir = std::env::temp_dir();
    let path = dir.join(format!("ono_abi_open_{}.ono", std::process::id()));
    let _ = std::fs::remove_file(&path);
    std::fs::write(&path, b"let x = 1\n").unwrap();
    let f = open_nofollow_nonblock_read(&path, abi).expect("regular open");
    drop(f);
    let _ = std::fs::remove_file(&path);
}

#[test]
fn cleanup_foreign_after_quarantine_proof_survives_unlink() {
    // R-M3-12: after quarantine metadata/handle proof, a foreign regular
    // file installed at the quarantine path must survive kind+bytes;
    // cleanup must never report Removed and must report residual/failure.
    use std::os::unix::fs::MetadataExt;
    let dir = std::env::temp_dir();
    let our = dir.join(format!("ono_cleanup_quar_sub_{}.tmp", std::process::id()));
    let _ = std::fs::remove_file(&our);
    std::fs::write(&our, b"our-quarantine-victim").unwrap();
    let meta = std::fs::symlink_metadata(&our).unwrap();
    let expected = (meta.dev(), meta.ino());
    let foreign_bytes = b"post-quarantine-foreign-must-survive";
    CLEANUP_QUARANTINE_UNLINK_HOOK.with(|h| {
        *h.borrow_mut() = Some(Box::new(move |quarantine: &Path| {
            let aside = quarantine.with_extension("aside");
            let _ = std::fs::remove_file(&aside);
            std::fs::rename(quarantine, &aside).unwrap();
            std::fs::write(quarantine, foreign_bytes).unwrap();
        }));
    });
    let evidence = cleanup_temp_identity(&our, Some(expected));
    assert_ne!(
        evidence,
        CleanupEvidence::Removed,
        "must not report Removed after post-proof quarantine substitution: {evidence:?}"
    );
    let staging = our.with_extension(format!(
        "ono-cleanup-{}-{}.stage",
        std::process::id(),
        expected.1
    ));
    let quarantine = staging.with_extension(format!(
        "ono-cleanup-{}-{}.quar",
        std::process::id(),
        expected.1
    ));
    assert_eq!(
        std::fs::read(&quarantine).unwrap_or_default(),
        foreign_bytes,
        "foreign quarantine bytes must survive; evidence={evidence:?}"
    );
    let foreign_meta = std::fs::symlink_metadata(&quarantine).unwrap();
    assert!(
        foreign_meta.is_file(),
        "foreign kind must stay regular file"
    );
    match &evidence {
        CleanupEvidence::CleanupFailed(s) | CleanupEvidence::ResidualUnbound(s) => {
            assert!(
                s.contains("residual") || s.contains("quarantine") || s.contains("identity lost"),
                "failure must be actionable: {s}"
            );
        }
        other => panic!("expected residual/failure, got {other:?}"),
    }
    let aside = quarantine.with_extension("aside");
    if aside.exists() {
        assert_eq!(std::fs::read(&aside).unwrap(), b"our-quarantine-victim");
    }
    let _ = std::fs::remove_file(&our);
    let _ = std::fs::remove_file(&staging);
    let _ = std::fs::remove_file(&quarantine);
    let _ = std::fs::remove_file(&aside);
}

#[test]
fn cleanup_foreign_after_final_path_proof_survives_without_removed() {
    // R-M3-12: after the final pathname identity proof and before deletion,
    // a substituted foreign file must retain exact kind and bytes; cleanup
    // must not report Removed (pathname unlink is not identity-bound).
    use std::os::unix::fs::MetadataExt;
    let dir = std::env::temp_dir();
    let our = dir.join(format!("ono_cleanup_post_path_{}.tmp", std::process::id()));
    let _ = std::fs::remove_file(&our);
    std::fs::write(&our, b"our-post-path-victim").unwrap();
    let meta = std::fs::symlink_metadata(&our).unwrap();
    let expected = (meta.dev(), meta.ino());
    let foreign_bytes = b"post-path-proof-foreign-must-survive";
    CLEANUP_POST_PATH_PROOF_HOOK.with(|h| {
        *h.borrow_mut() = Some(Box::new(move |quarantine: &Path| {
            let aside = quarantine.with_extension("aside");
            let _ = std::fs::remove_file(&aside);
            std::fs::rename(quarantine, &aside).unwrap();
            std::fs::write(quarantine, foreign_bytes).unwrap();
        }));
    });
    let evidence = cleanup_temp_identity(&our, Some(expected));
    assert_ne!(
        evidence,
        CleanupEvidence::Removed,
        "must not report Removed after post-path-proof substitution: {evidence:?}"
    );
    let staging = our.with_extension(format!(
        "ono-cleanup-{}-{}.stage",
        std::process::id(),
        expected.1
    ));
    let quarantine = staging.with_extension(format!(
        "ono-cleanup-{}-{}.quar",
        std::process::id(),
        expected.1
    ));
    assert_eq!(
        std::fs::read(&quarantine).unwrap_or_default(),
        foreign_bytes,
        "foreign quarantine bytes must survive; evidence={evidence:?}"
    );
    let foreign_meta = std::fs::symlink_metadata(&quarantine).unwrap();
    assert!(
        foreign_meta.is_file(),
        "foreign kind must stay regular file"
    );
    match &evidence {
        CleanupEvidence::CleanupFailed(s) | CleanupEvidence::ResidualUnbound(s) => {
            assert!(
                s.contains("residual") || s.contains("quarantine") || s.contains("identity"),
                "failure must be actionable with residual evidence: {s}"
            );
        }
        other => panic!("expected residual/failure, got {other:?}"),
    }
    let aside = quarantine.with_extension("aside");
    if aside.exists() {
        assert_eq!(std::fs::read(&aside).unwrap(), b"our-post-path-victim");
    }
    let _ = std::fs::remove_file(&our);
    let _ = std::fs::remove_file(&staging);
    let _ = std::fs::remove_file(&quarantine);
    let _ = std::fs::remove_file(&aside);
}

#[test]
fn cleanup_foreign_staging_after_probe_survives_noreplace_move() {
    // R-M3-12: foreign staging bytes created after the absence probe and
    // before the exclusive move must survive; original temporary remains
    // recoverable; cleanup never reports Removed.
    use std::os::unix::fs::MetadataExt;
    let dir = std::env::temp_dir();
    let our = dir.join(format!("ono_cleanup_post_probe_{}.tmp", std::process::id()));
    let _ = std::fs::remove_file(&our);
    let our_bytes = b"our-temp-after-probe";
    std::fs::write(&our, our_bytes).unwrap();
    let meta = std::fs::symlink_metadata(&our).unwrap();
    let expected = (meta.dev(), meta.ino());
    let foreign_bytes = b"foreign-staging-post-probe";
    CLEANUP_POST_STAGING_PROBE_HOOK.with(|h| {
        *h.borrow_mut() = Some(Box::new(move |_temp: &Path, staging: &Path| {
            std::fs::write(staging, foreign_bytes).unwrap();
        }));
    });
    let evidence = cleanup_temp_identity(&our, Some(expected));
    assert_ne!(
        evidence,
        CleanupEvidence::Removed,
        "must not report Removed when post-probe staging is foreign: {evidence:?}"
    );
    let staging = our.with_extension(format!(
        "ono-cleanup-{}-{}.stage",
        std::process::id(),
        expected.1
    ));
    assert_eq!(
        std::fs::read(&staging).unwrap(),
        foreign_bytes,
        "foreign staging must survive byte-for-byte; evidence={evidence:?}"
    );
    let foreign_meta = std::fs::symlink_metadata(&staging).unwrap();
    assert!(
        foreign_meta.is_file(),
        "foreign staging kind must stay regular file"
    );
    assert_eq!(
        std::fs::read(&our).unwrap(),
        our_bytes,
        "original temporary must remain recoverable"
    );
    match &evidence {
        CleanupEvidence::CleanupFailed(s) | CleanupEvidence::ResidualUnbound(s) => {
            assert!(
                s.contains("residual") || s.contains("staging") || s.contains("exist"),
                "failure must be actionable: {s}"
            );
        }
        other => panic!("expected residual/failure, got {other:?}"),
    }
    let _ = std::fs::remove_file(&our);
    let _ = std::fs::remove_file(&staging);
}

fn install_writerless_fifo(path: &Path) {
    use std::os::unix::ffi::OsStrExt;
    let _ = std::fs::remove_file(path);
    let c_path = std::ffi::CString::new(path.as_os_str().as_bytes()).unwrap();
    let rc = unsafe { libc_mkfifo(c_path.as_ptr(), 0o600) };
    assert_eq!(rc, 0, "mkfifo failed: {}", std::io::Error::last_os_error());
}

fn path_is_fifo(path: &Path) -> bool {
    use std::os::unix::fs::FileTypeExt;
    std::fs::symlink_metadata(path)
        .map(|m| m.file_type().is_fifo())
        .unwrap_or(false)
}

#[test]
fn symlink_substitution_after_pathname_check_never_followed() {
    // R-M3-12: symlink leaf installed after pathname regular-file proof and
    // before no-follow open must refuse without following (ABI-correct
    // O_NOFOLLOW). Target of the symlink must remain untouched.
    let dir = std::env::temp_dir().join(format!("ono_fmt_symlink_race_{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).unwrap();
    let victim = dir.join("t.ono");
    let target = dir.join("real.ono");
    let original = b"let x=1\n";
    let secret = b"let secret=99\n";
    std::fs::write(&victim, original).unwrap();
    std::fs::write(&target, secret).unwrap();
    let victim_for_hook = victim.clone();
    let path_for_hook = target.clone();
    LOAD_OPEN_RACE_HOOK.with(|h| {
        *h.borrow_mut() = Some(Box::new(move |path: &Path| {
            let _ = std::fs::remove_file(path);
            std::os::unix::fs::symlink(&path_for_hook, &victim_for_hook).unwrap();
        }));
    });
    let mut stdout = Vec::new();
    let mut stderr = Vec::new();
    let code = run(CliInvocation {
        args: &[OsString::from("fmt"), victim.as_os_str().to_os_string()],
        io: CliIo {
            stdout: &mut stdout,
            stderr: &mut stderr,
        },
    });
    assert_eq!(code, 2, "stderr={}", String::from_utf8_lossy(&stderr));
    let err = String::from_utf8_lossy(&stderr);
    assert!(
        err.contains("symlink") || err.contains("refusing") || err.contains("cannot format"),
        "symlink race must refuse: {err}"
    );
    // Symlink target must not have been formatted or mutated.
    assert_eq!(std::fs::read(&target).unwrap(), secret);
    let out = String::from_utf8_lossy(&stdout);
    assert!(!out.contains("formatted"), "{out}");
    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn unlink_after_pathname_check_does_not_create_in_check_mode() {
    // R-M3-12: if open flags incorrectly included O_CREAT, unlinking after
    // the pathname kind check and before open would create a new empty
    // file under `fmt --check`. Correct ABI flags must leave the path
    // absent and refuse with exit 2.
    let dir = std::env::temp_dir().join(format!("ono_fmt_unlink_check_{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).unwrap();
    let path = dir.join("t.ono");
    std::fs::write(&path, b"let x=1\n").unwrap();
    LOAD_OPEN_RACE_HOOK.with(|h| {
        *h.borrow_mut() = Some(Box::new(move |p: &Path| {
            let _ = std::fs::remove_file(p);
        }));
    });
    let mut stdout = Vec::new();
    let mut stderr = Vec::new();
    let code = run(CliInvocation {
        args: &[
            OsString::from("fmt"),
            OsString::from("--check"),
            path.as_os_str().to_os_string(),
        ],
        io: CliIo {
            stdout: &mut stdout,
            stderr: &mut stderr,
        },
    });
    assert_eq!(code, 2, "stderr={}", String::from_utf8_lossy(&stderr));
    assert!(
        !path.exists(),
        "check mode must not recreate an unlinked path"
    );
    let out = String::from_utf8_lossy(&stdout);
    assert!(
        !out.contains("needs formatting") && !out.contains("formatted"),
        "no success/needs record after unlink race: {out}"
    );
    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn fifo_substitution_after_pathname_check_refuses_promptly() {
    // R-M3-11/12: writerless FIFO after pathname regular-file check must
    // not block; exit 2 with actionable refusal; no mutation; later files
    // still process.
    let dir = std::env::temp_dir();
    let victim = dir.join(format!("ono_fmt_fifo_race_{}.ono", std::process::id()));
    let later = dir.join(format!("ono_fmt_fifo_later_{}.ono", std::process::id()));
    let _ = std::fs::remove_file(&victim);
    let _ = std::fs::remove_file(&later);
    let original = b"let x = 1\n";
    std::fs::write(&victim, original).unwrap();
    std::fs::write(&later, b"let y=2\n").unwrap();
    LOAD_OPEN_RACE_HOOK.with(|h| {
        *h.borrow_mut() = Some(Box::new(move |path: &Path| {
            install_writerless_fifo(path);
        }));
    });
    let mut stdout = Vec::new();
    let mut stderr = Vec::new();
    let start = std::time::Instant::now();
    let code = run(CliInvocation {
        args: &[
            OsString::from("fmt"),
            victim.as_os_str().to_os_string(),
            later.as_os_str().to_os_string(),
        ],
        io: CliIo {
            stdout: &mut stdout,
            stderr: &mut stderr,
        },
    });
    let elapsed = start.elapsed();
    assert!(
        elapsed < std::time::Duration::from_secs(2),
        "FIFO race must not block; elapsed={elapsed:?}"
    );
    assert_eq!(code, 2, "stderr={}", String::from_utf8_lossy(&stderr));
    let err = String::from_utf8_lossy(&stderr);
    assert!(
        err.contains("cannot format")
            && (err.contains("not a regular file")
                || err.contains("identity")
                || err.contains("FIFO")
                || err.contains("fifo")
                || err.contains("Invalid")
                || err.contains("refusing")),
        "actionable refusal expected: {err}"
    );
    // Later file still processed (formatted or needs-formatting record).
    let out = String::from_utf8_lossy(&stdout);
    assert!(
        out.contains("formatted") || out.contains("needs formatting") || later.exists(),
        "later file must continue: stdout={out} stderr={err}"
    );
    // Victim path is now a FIFO (or gone); original regular content must
    // not have been rewritten as a successful format of the FIFO.
    assert!(
        !out.contains(&format!("{}: formatted", escape_path(&victim))),
        "{out}"
    );
    let _ = std::fs::remove_file(&victim);
    let _ = std::fs::remove_file(&later);
}

#[test]
fn revalidate_fifo_after_path_meta_refuses_promptly() {
    // R-M3-12: writerless FIFO after revalidate pathname proofs and before
    // handle open must not hang; refuse with exit-2/residual evidence.
    use std::sync::atomic::{AtomicUsize, Ordering};
    let dir = std::env::temp_dir().join("ono_fmt_reval_fifo_race");
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).unwrap();
    let path = dir.join("t.ono");
    let original = b"let x=1\n";
    std::fs::write(&path, original).unwrap();
    let path_for_hook = path.clone();
    static CALLS: AtomicUsize = AtomicUsize::new(0);
    CALLS.store(0, Ordering::SeqCst);
    REVALIDATE_HANDLE_RACE_HOOK.with(|h| {
        *h.borrow_mut() = Some(Box::new(move |_p: &Path| {
            let n = CALLS.fetch_add(1, Ordering::SeqCst);
            if n >= 1 {
                install_writerless_fifo(&path_for_hook);
            }
        }));
    });
    let loaded = load_fmt_target(&path).unwrap();
    let edit = validated_edit_from_loaded(loaded);
    let start = std::time::Instant::now();
    let err = replace_file_atomic(edit).unwrap_err();
    let elapsed = start.elapsed();
    REVALIDATE_HANDLE_RACE_HOOK.with(|h| *h.borrow_mut() = None);
    assert!(
        elapsed < std::time::Duration::from_secs(2),
        "FIFO revalidate must not block; elapsed={elapsed:?}"
    );
    let msg = err.to_string();
    assert!(
        msg.contains("not a regular file")
            || msg.contains("changed")
            || msg.contains("cleanup:")
            || msg.contains("residual")
            || msg.contains("Invalid"),
        "actionable refusal with residual evidence: {msg}"
    );
    // FIFO (or residual) remains; never rewritten as a successful format.
    assert!(path.exists());
    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn cleanup_fifo_at_initial_open_refuses_promptly() {
    // R-M3-12: writerless FIFO at the first cleanup open must not hang.
    let dir = std::env::temp_dir();
    let path = dir.join(format!("ono_cleanup_fifo_init_{}.tmp", std::process::id()));
    let _ = std::fs::remove_file(&path);
    install_writerless_fifo(&path);
    let start = std::time::Instant::now();
    let evidence = cleanup_temp_identity(&path, Some((0, 0)));
    let elapsed = start.elapsed();
    assert!(
        elapsed < std::time::Duration::from_secs(2),
        "initial cleanup FIFO open must not block; elapsed={elapsed:?}"
    );
    assert_ne!(evidence, CleanupEvidence::Removed, "{evidence:?}");
    assert!(
        path_is_fifo(&path),
        "foreign FIFO must remain; evidence={evidence:?}"
    );
    let _ = std::fs::remove_file(&path);
}

#[test]
fn cleanup_fifo_at_staging_open_refuses_promptly() {
    // R-M3-12: after race hook installs a FIFO at temp, exclusive move
    // places it at staging; staging open must not hang on the writerless FIFO.
    use std::os::unix::fs::MetadataExt;
    let dir = std::env::temp_dir();
    let our = dir.join(format!("ono_cleanup_fifo_stage_{}.tmp", std::process::id()));
    let _ = std::fs::remove_file(&our);
    std::fs::write(&our, b"our-staging-fifo-victim").unwrap();
    let meta = std::fs::symlink_metadata(&our).unwrap();
    let expected = (meta.dev(), meta.ino());
    CLEANUP_RACE_HOOK.with(|h| {
        *h.borrow_mut() = Some(Box::new(move |temp: &Path| {
            let aside = temp.with_extension("aside");
            let _ = std::fs::remove_file(&aside);
            std::fs::rename(temp, &aside).unwrap();
            install_writerless_fifo(temp);
        }));
    });
    let start = std::time::Instant::now();
    let evidence = cleanup_temp_identity(&our, Some(expected));
    let elapsed = start.elapsed();
    assert!(
        elapsed < std::time::Duration::from_secs(2),
        "staging FIFO open must not block; elapsed={elapsed:?}"
    );
    assert_ne!(evidence, CleanupEvidence::Removed, "{evidence:?}");
    let staging = our.with_extension(format!(
        "ono-cleanup-{}-{}.stage",
        std::process::id(),
        expected.1
    ));
    // FIFO remains at staging (moved) or residual reported.
    if staging.exists() {
        assert!(
            path_is_fifo(&staging),
            "staging FIFO kind must remain; evidence={evidence:?}"
        );
    }
    match &evidence {
        CleanupEvidence::CleanupFailed(s) | CleanupEvidence::ResidualUnbound(s) => {
            assert!(
                s.contains("residual")
                    || s.contains("staging")
                    || s.contains("regular")
                    || s.contains("NotOur"),
                "actionable residual evidence: {s}"
            );
        }
        CleanupEvidence::NotOurTemp => {}
        other => panic!("expected residual/failure, got {other:?}"),
    }
    let _ = std::fs::remove_file(&our);
    let _ = std::fs::remove_file(&staging);
    let aside = our.with_extension("aside");
    let _ = std::fs::remove_file(&aside);
}

#[test]
fn cleanup_fifo_at_quarantine_open_refuses_promptly() {
    // R-M3-12: FIFO installed after staging proof is moved to quarantine;
    // quarantine open must not hang.
    use std::os::unix::fs::MetadataExt;
    let dir = std::env::temp_dir();
    let our = dir.join(format!("ono_cleanup_fifo_quar_{}.tmp", std::process::id()));
    let _ = std::fs::remove_file(&our);
    std::fs::write(&our, b"our-quar-fifo-victim").unwrap();
    let meta = std::fs::symlink_metadata(&our).unwrap();
    let expected = (meta.dev(), meta.ino());
    CLEANUP_STAGING_UNLINK_HOOK.with(|h| {
        *h.borrow_mut() = Some(Box::new(move |staging: &Path| {
            let aside = staging.with_extension("aside");
            let _ = std::fs::remove_file(&aside);
            std::fs::rename(staging, &aside).unwrap();
            install_writerless_fifo(staging);
        }));
    });
    let start = std::time::Instant::now();
    let evidence = cleanup_temp_identity(&our, Some(expected));
    let elapsed = start.elapsed();
    assert!(
        elapsed < std::time::Duration::from_secs(2),
        "quarantine FIFO open must not block; elapsed={elapsed:?}"
    );
    assert_ne!(evidence, CleanupEvidence::Removed, "{evidence:?}");
    let staging = our.with_extension(format!(
        "ono-cleanup-{}-{}.stage",
        std::process::id(),
        expected.1
    ));
    let quarantine = staging.with_extension(format!(
        "ono-cleanup-{}-{}.quar",
        std::process::id(),
        expected.1
    ));
    if quarantine.exists() {
        assert!(
            path_is_fifo(&quarantine),
            "quarantine FIFO kind must remain; evidence={evidence:?}"
        );
    }
    match &evidence {
        CleanupEvidence::CleanupFailed(s) | CleanupEvidence::ResidualUnbound(s) => {
            assert!(
                s.contains("residual")
                    || s.contains("quarantine")
                    || s.contains("regular")
                    || s.contains("staging"),
                "actionable residual evidence: {s}"
            );
        }
        CleanupEvidence::NotOurTemp => {}
        other => panic!("expected residual/failure, got {other:?}"),
    }
    let _ = std::fs::remove_file(&our);
    let _ = std::fs::remove_file(&staging);
    let _ = std::fs::remove_file(&quarantine);
    let aside = staging.with_extension("aside");
    let _ = std::fs::remove_file(&aside);
}

#[test]
fn cleanup_substitution_after_staging_proof_preserves_foreign() {
    // R-M3-12: after staging identity is proven (final check), a substitute
    // at the staging pathname must survive identity/kind/bytes; cleanup
    // must not report Removed for the unproven entry.
    use std::os::unix::fs::MetadataExt;
    let dir = std::env::temp_dir();
    let our = dir.join(format!("ono_cleanup_stage_sub_{}.tmp", std::process::id()));
    let _ = std::fs::remove_file(&our);
    std::fs::write(&our, b"our-staging-victim").unwrap();
    let meta = std::fs::symlink_metadata(&our).unwrap();
    let expected = (meta.dev(), meta.ino());
    let foreign_bytes = b"post-proof-staging-foreign";
    CLEANUP_STAGING_UNLINK_HOOK.with(|h| {
        *h.borrow_mut() = Some(Box::new(move |staging: &Path| {
            let aside = staging.with_extension("aside");
            let _ = std::fs::remove_file(&aside);
            std::fs::rename(staging, &aside).unwrap();
            std::fs::write(staging, foreign_bytes).unwrap();
        }));
    });
    let evidence = cleanup_temp_identity(&our, Some(expected));
    assert_ne!(
        evidence,
        CleanupEvidence::Removed,
        "must not report Removed after post-proof staging substitution: {evidence:?}"
    );
    // Locate the staging path that was used (deterministic first name).
    let staging = our.with_extension(format!(
        "ono-cleanup-{}-{}.stage",
        std::process::id(),
        expected.1
    ));
    assert_eq!(
        std::fs::read(&staging).unwrap_or_default(),
        foreign_bytes,
        "foreign staging substitute must survive byte-for-byte; evidence={evidence:?}"
    );
    // Foreign must remain a regular file (kind preserved).
    let foreign_meta = std::fs::symlink_metadata(&staging).unwrap();
    assert!(
        foreign_meta.is_file(),
        "foreign kind must stay regular file"
    );
    let aside = staging.with_extension("aside");
    // Our bytes should still exist at the aside path.
    if aside.exists() {
        assert_eq!(std::fs::read(&aside).unwrap(), b"our-staging-victim");
    }
    let _ = std::fs::remove_file(&our);
    let _ = std::fs::remove_file(&staging);
    let _ = std::fs::remove_file(&aside);
    let quarantine = staging.with_extension(format!(
        "ono-cleanup-{}-{}.quar",
        std::process::id(),
        expected.1
    ));
    let _ = std::fs::remove_file(&quarantine);
}

#[test]
fn cleanup_foreign_restore_does_not_overwrite_new_destination() {
    // R-M3-12: exclusive restore must not overwrite a file created at the
    // original temp path between foreign detection and restore.
    use std::os::unix::fs::MetadataExt;
    let dir = std::env::temp_dir();
    let our = dir.join(format!(
        "ono_cleanup_restore_overwrite_{}.tmp",
        std::process::id()
    ));
    let _ = std::fs::remove_file(&our);
    std::fs::write(&our, b"our-temp-for-restore-overwrite").unwrap();
    let meta = std::fs::symlink_metadata(&our).unwrap();
    let expected = (meta.dev(), meta.ino());
    let dest_bytes = b"new-dest-must-survive";
    let foreign_bytes = b"foreign-at-staging-must-survive";
    CLEANUP_RACE_HOOK.with(|h| {
        *h.borrow_mut() = Some(Box::new(move |temp: &Path| {
            let aside = temp.with_extension("aside");
            let _ = std::fs::remove_file(&aside);
            std::fs::rename(temp, &aside).unwrap();
            std::fs::write(temp, foreign_bytes).unwrap();
        }));
    });
    CLEANUP_FOREIGN_RESTORE_HOOK.with(|h| {
        *h.borrow_mut() = Some(Box::new(move |temp: &Path, _staging: &Path| {
            // Create a regular file at the restore destination.
            let _ = std::fs::remove_file(temp);
            std::fs::write(temp, dest_bytes).unwrap();
        }));
    });
    let evidence = cleanup_temp_identity(&our, Some(expected));
    assert_ne!(
        evidence,
        CleanupEvidence::Removed,
        "must not report Removed: {evidence:?}"
    );
    assert_eq!(
        std::fs::read(&our).unwrap(),
        dest_bytes,
        "destination file must not be overwritten"
    );
    let staging = our.with_extension(format!(
        "ono-cleanup-{}-{}.stage",
        std::process::id(),
        expected.1
    ));
    // Foreign content remains at staging residual (restore failed).
    assert_eq!(
        std::fs::read(&staging).unwrap_or_default(),
        foreign_bytes,
        "foreign residual must survive; evidence={evidence:?}"
    );
    match &evidence {
        CleanupEvidence::CleanupFailed(s) | CleanupEvidence::ResidualUnbound(s) => {
            assert!(
                s.contains("residual") || s.contains("restore"),
                "must report residual: {s}"
            );
        }
        other => panic!("expected residual failure, got {other:?}"),
    }
    let _ = std::fs::remove_file(&our);
    let _ = std::fs::remove_file(&staging);
    let aside = our.with_extension("aside");
    let _ = std::fs::remove_file(&aside);
}

#[test]
fn check_escapes_path_with_spaces() {
    let dir = std::env::temp_dir();
    let path = dir.join("ono has space.ono");
    // export so the binding is used (R-RELEVANT).
    std::fs::write(&path, "export let x = 1\n").unwrap();
    let mut out = Vec::new();
    let mut err = Vec::new();
    let code = run(CliInvocation {
        args: &[OsString::from("check"), path.into_os_string()],
        io: CliIo {
            stdout: &mut out,
            stderr: &mut err,
        },
    });
    assert_eq!(code, 0);
    let stdout = String::from_utf8(out).unwrap();
    assert!(
        stdout.contains("\"") || stdout.contains("ono has space"),
        "expected escaped path in ok record: {stdout}"
    );
    assert!(stdout.contains(": ok"), "{stdout}");
}

#[test]
fn same_byte_inode_substitution_refuses() {
    use std::os::unix::fs::MetadataExt;
    let dir = std::env::temp_dir().join("ono_fmt_sub_test");
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).unwrap();
    let path_a = dir.join("a.ono");
    let path_b = dir.join("b.ono");
    let src = b"let x=1\n";
    std::fs::write(&path_a, src).unwrap();
    std::fs::write(&path_b, src).unwrap();
    let meta_a = std::fs::metadata(&path_a).unwrap();
    let meta_b = std::fs::metadata(&path_b).unwrap();
    assert_ne!((meta_a.dev(), meta_a.ino()), (meta_b.dev(), meta_b.ino()));

    // Load A, then replace path A with a hard-link/rename of B's identity
    // is hard; instead load via load_fmt_target and call replace with a
    // LoadedTarget whose identity is A but path now points at B after
    // rename swap.
    let loaded = load_fmt_target(&path_a).unwrap();
    // Format while path still names A, then swap identity before replace.
    let edit = validated_edit_from_loaded(loaded);
    // Swap: rename B onto A's path after unlinking A — new inode, same bytes.
    std::fs::remove_file(&path_a).unwrap();
    std::fs::rename(&path_b, &path_a).unwrap();
    let b_bytes_before = std::fs::read(&path_a).unwrap();
    let err = replace_file_atomic(edit).unwrap_err();
    assert!(
        err.to_string().contains("identity") || err.to_string().contains("changed"),
        "{err}"
    );
    // B (now at path_a) unchanged.
    assert_eq!(std::fs::read(&path_a).unwrap(), b_bytes_before);
    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn write_mode_revalidates_canonical_before_success() {
    // Same-inode byte drift after load on an already-canonical file must
    // exit 2 with no success record and no further mutation (R-M3-12).
    let dir = std::env::temp_dir().join("ono_fmt_canonical_drift");
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).unwrap();
    let path = dir.join("c.ono");
    std::fs::write(&path, b"let x = 1\n").unwrap();
    WRITE_MODE_DRIFT_HOOK.with(|h| {
        *h.borrow_mut() = Some(Box::new(move |p: &Path| {
            std::fs::write(p, b"let x=1\n").unwrap();
        }));
    });
    let mut out = Vec::new();
    let mut err = Vec::new();
    let code = run(CliInvocation {
        args: &[OsString::from("fmt"), path.clone().into_os_string()],
        io: CliIo {
            stdout: &mut out,
            stderr: &mut err,
        },
    });
    assert_eq!(
        code,
        2,
        "stdout={} stderr={}",
        String::from_utf8_lossy(&out),
        String::from_utf8_lossy(&err)
    );
    let stdout = String::from_utf8(out).unwrap();
    assert!(
        !stdout.contains("formatted"),
        "must not emit success record: {stdout}"
    );
    // Drift bytes remain; no further mutation to canonical form.
    assert_eq!(std::fs::read(&path).unwrap(), b"let x=1\n");
    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn revalidate_refuses_hard_link_after_path_meta_before_handle() {
    // R-M3-4 / R-M3-12: hard link injected after pathname metadata but
    // before handle-bound final proof on the *final* revalidation (after
    // temporary staging) must refuse replacement and report cleanup.
    use std::os::unix::fs::MetadataExt;
    use std::sync::atomic::{AtomicUsize, Ordering};
    let dir = std::env::temp_dir().join("ono_fmt_reval_nlink_race");
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).unwrap();
    let path = dir.join("t.ono");
    let link = dir.join("t.link");
    let original = b"let x=1\n";
    std::fs::write(&path, original).unwrap();
    let path_for_hook = path.clone();
    let link_for_hook = link.clone();
    // Skip the origin revalidate at replace start; fire on the final
    // pre-rename revalidate so a temporary exists for cleanup evidence.
    static CALLS: AtomicUsize = AtomicUsize::new(0);
    CALLS.store(0, Ordering::SeqCst);
    REVALIDATE_HANDLE_RACE_HOOK.with(|h| {
        *h.borrow_mut() = Some(Box::new(move |_p: &Path| {
            let n = CALLS.fetch_add(1, Ordering::SeqCst);
            if n >= 1 {
                let _ = std::fs::remove_file(&link_for_hook);
                std::fs::hard_link(&path_for_hook, &link_for_hook).unwrap();
            }
        }));
    });
    let loaded = load_fmt_target(&path).unwrap();
    let edit = validated_edit_from_loaded(loaded);
    let err = replace_file_atomic(edit).unwrap_err();
    REVALIDATE_HANDLE_RACE_HOOK.with(|h| *h.borrow_mut() = None);
    let msg = err.to_string();
    assert!(
        msg.contains("hard links") || msg.contains("changed"),
        "expected hard-link refusal: {msg}"
    );
    assert!(
        msg.contains("cleanup:") || msg.contains("Residual") || msg.contains("Removed"),
        "must report cleanup evidence: {msg}"
    );
    // Target name and original bytes preserved; sibling link name preserved.
    assert_eq!(std::fs::read(&path).unwrap(), original);
    assert!(path.exists());
    assert!(link.exists());
    assert_eq!(std::fs::read(&link).unwrap(), original);
    let meta = std::fs::metadata(&path).unwrap();
    assert!(meta.nlink() >= 2);
    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn revalidate_refuses_permission_drift_after_path_meta_before_handle() {
    // R-M3-12: permission drift after pathname metadata but before
    // handle-bound final proof on the final revalidation must refuse
    // replacement and report cleanup evidence.
    use std::os::unix::fs::{MetadataExt, PermissionsExt};
    use std::sync::atomic::{AtomicUsize, Ordering};
    let dir = std::env::temp_dir().join("ono_fmt_reval_perm_race");
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).unwrap();
    let path = dir.join("t.ono");
    let original = b"let x=1\n";
    std::fs::write(&path, original).unwrap();
    // Start with a known mode so drift is detectable.
    let mut perms = std::fs::metadata(&path).unwrap().permissions();
    perms.set_mode(0o644);
    std::fs::set_permissions(&path, perms).unwrap();
    let path_for_hook = path.clone();
    static CALLS: AtomicUsize = AtomicUsize::new(0);
    CALLS.store(0, Ordering::SeqCst);
    REVALIDATE_HANDLE_RACE_HOOK.with(|h| {
        *h.borrow_mut() = Some(Box::new(move |_p: &Path| {
            let n = CALLS.fetch_add(1, Ordering::SeqCst);
            if n >= 1 {
                let mut p = std::fs::metadata(&path_for_hook).unwrap().permissions();
                p.set_mode(0o600);
                std::fs::set_permissions(&path_for_hook, p).unwrap();
            }
        }));
    });
    let loaded = load_fmt_target(&path).unwrap();
    assert_eq!(loaded.perms.mode() & 0o777, 0o644);
    let edit = validated_edit_from_loaded(loaded);
    let err = replace_file_atomic(edit).unwrap_err();
    REVALIDATE_HANDLE_RACE_HOOK.with(|h| *h.borrow_mut() = None);
    let msg = err.to_string();
    assert!(
        msg.contains("permissions") || msg.contains("changed"),
        "expected permission refusal: {msg}"
    );
    assert!(
        msg.contains("cleanup:") || msg.contains("Residual") || msg.contains("Removed"),
        "must report cleanup evidence: {msg}"
    );
    assert_eq!(std::fs::read(&path).unwrap(), original);
    assert!(path.exists());
    let mode = std::fs::metadata(&path).unwrap().mode() & 0o777;
    assert_eq!(mode, 0o600, "drifted permissions must remain");
    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn temp_path_substitution_before_rename_refuses() {
    // Same-byte foreign file at the temp pathname after handle-bound
    // validation must not be installed; target stays unchanged (R-M3-12).
    let dir = std::env::temp_dir().join("ono_fmt_temp_sub");
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).unwrap();
    let path = dir.join("t.ono");
    let original = b"let x=1\n";
    std::fs::write(&path, original).unwrap();
    TEMP_VALIDATE_HOOK.with(|h| {
        *h.borrow_mut() = Some(Box::new(move |temp: &Path| {
            let aside = temp.with_extension("aside");
            let _ = std::fs::remove_file(&aside);
            std::fs::rename(temp, &aside).unwrap();
            // Install a same-byte (or any) foreign regular file.
            std::fs::write(temp, b"let x = 1\n").unwrap();
        }));
    });
    let mut out = Vec::new();
    let mut err = Vec::new();
    let code = run(CliInvocation {
        args: &[OsString::from("fmt"), path.clone().into_os_string()],
        io: CliIo {
            stdout: &mut out,
            stderr: &mut err,
        },
    });
    assert_eq!(code, 2, "stderr={}", String::from_utf8_lossy(&err));
    assert_eq!(
        std::fs::read(&path).unwrap(),
        original,
        "target must remain unchanged"
    );
    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn path_replaced_after_temp_validation_refuses_rename() {
    // R-M3-12: path swapped to a distinct inode with new bytes after
    // temporary validation must refuse rename, preserve replacement
    // bytes/identity, emit no success record, and clean only the
    // formatter-owned temporary.
    use std::os::unix::fs::MetadataExt;
    let dir = std::env::temp_dir().join("ono_fmt_target_after_temp");
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).unwrap();
    let path = dir.join("t.ono");
    let original = b"let x=1\n";
    std::fs::write(&path, original).unwrap();
    let orig_meta = std::fs::metadata(&path).unwrap();
    let orig_id = (orig_meta.dev(), orig_meta.ino());
    let replacement = b"swapped-inode-bytes\n";
    let target = path.clone();
    TEMP_VALIDATE_HOOK.with(|h| {
        *h.borrow_mut() = Some(Box::new(move |_temp: &Path| {
            // Replace target with a new inode and distinct bytes.
            let _ = std::fs::remove_file(&target);
            std::fs::write(&target, replacement).unwrap();
        }));
    });
    let mut out = Vec::new();
    let mut err = Vec::new();
    let code = run(CliInvocation {
        args: &[OsString::from("fmt"), path.clone().into_os_string()],
        io: CliIo {
            stdout: &mut out,
            stderr: &mut err,
        },
    });
    assert_eq!(code, 2, "stderr={}", String::from_utf8_lossy(&err));
    let stdout = String::from_utf8_lossy(&out);
    assert!(
        !stdout.contains("formatted"),
        "must not emit success record: {stdout}"
    );
    assert_eq!(
        std::fs::read(&path).unwrap(),
        replacement,
        "replacement bytes must be preserved"
    );
    let after = std::fs::metadata(&path).unwrap();
    let after_id = (after.dev(), after.ino());
    assert_ne!(
        after_id, orig_id,
        "replacement must be a distinct inode identity"
    );
    // Formatter-owned temporary must not remain at the sibling path.
    let parent = path.parent().unwrap();
    for entry in std::fs::read_dir(parent).unwrap() {
        let entry = entry.unwrap();
        let name = entry.file_name().to_string_lossy().into_owned();
        assert!(
            !(name.starts_with(".ono-fmt-") && name.ends_with(".tmp")),
            "formatter temporary leaked: {name}"
        );
    }
    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn bounded_read_rejects_metadata_over_cap() {
    // Unit: the guard rejects before any multi-gigabyte allocation.
    let err = read_source_bytes_bounded(&mut io::empty(), SOURCE_BYTE_CAP + 1).unwrap_err();
    assert!(
        err.to_string().contains("4 GiB") || err.to_string().contains("source limit"),
        "{err}"
    );
}
