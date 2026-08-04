//! M7 hardening — durable end-to-end deliverable gate.
//!
//! Authority: `docs/plans/M7-plan.md` §1–§4. Walks positive + negative
//! inventories and asserts the full check / fmt / build / node / dirty-gate
//! matrix. Runs under `cargo test` (integration test binary).

use std::ffi::OsString;
use std::path::{Path, PathBuf};
use std::process::Command;

// ── CLI helper ────────────────────────────────────────────────────────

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
        .join("e2e_deliverable")
        .join(format!("{label}-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&p);
    std::fs::create_dir_all(&p).unwrap();
    p
}

fn list_ono(dir: &Path) -> Vec<PathBuf> {
    let mut files: Vec<_> = std::fs::read_dir(dir)
        .unwrap_or_else(|e| panic!("read {}: {e}", dir.display()))
        .map(|e| e.expect("entry").path())
        .filter(|p| p.extension().is_some_and(|ext| ext == "ono"))
        .collect();
    files.sort();
    files
}

// ── Positive inventory ────────────────────────────────────────────────

/// Closed fixture programs that must typecheck + format + build.
fn closed_fixtures() -> Vec<PathBuf> {
    let r = root();
    [
        "tests/fixtures/spec17.ono",
        "tests/fixtures/spec_4_4_pipelines.ono",
        "tests/fixtures/spec_7_2_load_config.ono",
        "tests/fixtures/spec_12_1_read_user.ono",
        "tests/fixtures/spec_12_2_extern.ono",
        "tests/fixtures/spec_2_4_leading_pipe_type.ono",
    ]
    .iter()
    .map(|p| r.join(p))
    .collect()
}

/// Spec snippet fixtures that are intentionally incomplete (parse/fmt only).
fn incomplete_fixtures() -> Vec<PathBuf> {
    let r = root();
    [
        "tests/fixtures/spec_2_4_pipeline_continuation.ono",
        "tests/fixtures/spec_8_3_let_forms.ono",
        "tests/fixtures/spec_8_4_bind_then_await.ono",
    ]
    .iter()
    .map(|p| r.join(p))
    .collect()
}

fn build_programs() -> Vec<PathBuf> {
    list_ono(&root().join("tests/build_programs"))
}

fn e2e_positive() -> Vec<PathBuf> {
    list_ono(&root().join("tests/e2e/positive"))
}

/// corpus/ok files that currently typecheck clean (R-M7-3 inventory).
fn corpus_ok_typeclean() -> Vec<PathBuf> {
    let r = root();
    [
        "tests/corpus/ok/literals.ono",
        "tests/corpus/ok/parse_empty_record_pattern.ono",
        "tests/corpus/ok/parse_extern.ono",
        "tests/corpus/ok/parse_extern_empty.ono",
        "tests/corpus/ok/parse_lambdas.ono",
        "tests/corpus/ok/parse_list_rest_headless.ono",
        "tests/corpus/ok/parse_template_multiline_hole.ono",
    ]
    .iter()
    .map(|p| r.join(p))
    .collect()
}

fn corpus_ok_all() -> Vec<PathBuf> {
    list_ono(&root().join("tests/corpus/ok"))
}

fn corpus_err_all() -> Vec<PathBuf> {
    list_ono(&root().join("tests/corpus/err"))
}

// ── Stage helpers ─────────────────────────────────────────────────────

fn assert_check_clean(path: &Path) {
    let (code, stdout, stderr) = run_cli(&["check", path.to_str().unwrap()]);
    assert_eq!(
        code,
        0,
        "check failed for {}\nstdout: {stdout}\nstderr: {stderr}",
        path.display()
    );
}

fn assert_fmt_check_clean(path: &Path) {
    let (code, stdout, stderr) = run_cli(&["fmt", "--check", path.to_str().unwrap()]);
    assert_eq!(
        code,
        0,
        "fmt --check failed for {}\nstdout: {stdout}\nstderr: {stderr}",
        path.display()
    );
}

fn assert_build_clean(path: &Path, out: &Path) {
    let (code, stdout, stderr) = run_cli(&[
        "build",
        path.to_str().unwrap(),
        "--out",
        out.to_str().unwrap(),
    ]);
    assert_eq!(
        code,
        0,
        "build failed for {}\nstdout: {stdout}\nstderr: {stderr}",
        path.display()
    );
    let stem = path.file_stem().unwrap().to_str().unwrap();
    let mjs = out.join(format!("{stem}.mjs"));
    assert!(
        mjs.is_file(),
        "build did not emit {} for {}",
        mjs.display(),
        path.display()
    );
    assert!(
        out.join("runtime/ono_runtime.mjs").is_file(),
        "runtime not copied for {}",
        path.display()
    );
}

fn assert_node_main(mjs: &Path) {
    let run_main = root().join("tests/web-esm-runner.mjs");
    let status = Command::new("node")
        .arg(&run_main)
        .arg(mjs)
        .status()
        .expect("spawn node");
    assert!(
        status.success(),
        "node failed for {} status={status:?}",
        mjs.display()
    );
}

fn has_export_main(path: &Path) -> bool {
    let text = std::fs::read_to_string(path).unwrap();
    text.contains("export function main") || text.contains("export async function main")
}

// ── Positive matrix ───────────────────────────────────────────────────

#[test]
fn positive_closed_fixtures_check_fmt_build() {
    for path in closed_fixtures() {
        assert_check_clean(&path);
        assert_fmt_check_clean(&path);
        let out = tmp_dir(&format!(
            "fix-{}",
            path.file_stem().unwrap().to_str().unwrap()
        ));
        assert_build_clean(&path, &out);
        if has_export_main(&path) {
            let stem = path.file_stem().unwrap().to_str().unwrap();
            assert_node_main(&out.join(format!("{stem}.mjs")));
        }
    }
}

#[test]
fn positive_build_programs_check_fmt_build_node() {
    for path in build_programs() {
        // helper.ono / userid.ono are libraries (no main) — still check/fmt/build.
        assert_check_clean(&path);
        assert_fmt_check_clean(&path);
        let out = tmp_dir(&format!(
            "bp-{}",
            path.file_stem().unwrap().to_str().unwrap()
        ));
        assert_build_clean(&path, &out);
        if has_export_main(&path) {
            let stem = path.file_stem().unwrap().to_str().unwrap();
            assert_node_main(&out.join(format!("{stem}.mjs")));
        }
    }
}

#[test]
fn positive_e2e_programs_check_fmt_build_node() {
    for path in e2e_positive() {
        assert_check_clean(&path);
        assert_fmt_check_clean(&path);
        let out = tmp_dir(&format!(
            "e2e-{}",
            path.file_stem().unwrap().to_str().unwrap()
        ));
        assert_build_clean(&path, &out);
        if has_export_main(&path) {
            let stem = path.file_stem().unwrap().to_str().unwrap();
            // extern_bind needs the foreign shim beside the emitted module.
            if stem == "extern_bind" {
                let shim_src = root().join("tests/e2e/positive/shim.js");
                std::fs::copy(&shim_src, out.join("shim.js")).expect("copy shim");
            }
            assert_node_main(&out.join(format!("{stem}.mjs")));
        }
    }
}

#[test]
fn positive_corpus_ok_parse_and_fmt() {
    for path in corpus_ok_all() {
        // Parse-clean: fmt --check must succeed (corpus/ok is lex+parse clean).
        assert_fmt_check_clean(&path);
        // Lex/parse via check when typeclean; incomplete files may type-fail.
        let typeclean = corpus_ok_typeclean();
        if typeclean.iter().any(|p| p == &path) {
            assert_check_clean(&path);
        } else {
            // Still must parse: check may exit 1 on type errors but must not
            // exit 2 (IO) and stderr must not be a parse refusal alone without
            // a diagnostic code — i.e. it got past lex/parse.
            let (code, _, stderr) = run_cli(&["check", path.to_str().unwrap()]);
            assert!(
                code == 0 || code == 1,
                "corpus/ok {} unexpected exit {code}: {stderr}",
                path.display()
            );
            if code == 1 {
                assert!(
                    stderr.contains("error["),
                    "expected type diagnostic for incomplete corpus/ok {}: {stderr}",
                    path.display()
                );
            }
        }
    }
}

#[test]
fn incomplete_fixtures_fmt_only_and_type_reject() {
    for path in incomplete_fixtures() {
        assert_fmt_check_clean(&path);
        let (code, _, stderr) = run_cli(&["check", path.to_str().unwrap()]);
        assert_eq!(
            code,
            1,
            "incomplete fixture {} should type-reject: {stderr}",
            path.display()
        );
        // build must not emit
        let out = tmp_dir(&format!(
            "incomp-{}",
            path.file_stem().unwrap().to_str().unwrap()
        ));
        let (bcode, _, berr) = run_cli(&[
            "build",
            path.to_str().unwrap(),
            "--out",
            out.to_str().unwrap(),
        ]);
        assert_eq!(bcode, 1, "build should reject {}: {berr}", path.display());
        let stem = path.file_stem().unwrap().to_str().unwrap();
        assert!(
            !out.join(format!("{stem}.mjs")).exists(),
            "dirty build must not emit for {}",
            path.display()
        );
    }
}

// ── Negative type codes ───────────────────────────────────────────────

/// (relative path under tests/e2e/negative, required diagnostic code substring)
fn type_error_cases() -> Vec<(&'static str, &'static str)> {
    vec![
        ("e0300_unbound.ono", "E0300"),
        ("e0311_field_non_record.ono", "E0311"),
        ("e0401_type_mismatch.ono", "E0401"),
        ("e0401_incomplete_if_value.ono", "E0401"),
        ("e0402_cannot_unify.ono", "E0402"),
        ("e0502_module_not_found.ono", "E0502"),
        ("e0502_bare_user_import.ono", "E0502"),
        ("e0502_file_missing_ext.ono", "E0502"),
        ("e0601_unknown_field.ono", "E0601"),
        ("e0631_single_ctor_payload.ono", "E0631"),
        ("e0632_record_rest.ono", "E0632"),
        ("e0633_type_equation.ono", "E0633"),
        ("e0711_wrong_label.ono", "E0711"),
        ("e0712_missing_label.ono", "E0712"),
        ("e0713_extra_label.ono", "E0713"),
        ("e0714_duplicate_label.ono", "E0714"),
        ("e0801_non_exhaustive.ono", "E0801"),
        ("e0802_redundant_arm.ono", "E0802"),
        ("e0803_identity_match.ono", "E0803"),
        ("e0804_single_arm_match.ono", "E0804"),
        ("e0805_dead_condition.ono", "E0805"),
        ("e0806_impossible_match_arm.ono", "E0806"),
        ("e0807_option_residual.ono", "E0807"),
        ("e0807_adt_residual.ono", "E0807"),
        ("e0810_incomparable.ono", "E0810"),
        ("e0811_dict_key.ono", "E0811"),
        ("e0820_template_hole.ono", "E0820"),
        ("e0830_bad_main.ono", "E0830"),
        ("e0840_question.ono", "E0840"),
        ("e0841_return.ono", "E0841"),
        ("e0841_incomplete_if_return.ono", "E0841"),
        ("e0841_return_in_value_block.ono", "E0841"),
        ("e0410_bool_return.ono", "E0410"),
        ("e0411_nullary_fn.ono", "E0411"),
        ("e0412_statement_if_produce_type.ono", "E0412"),
        ("e0412_incomplete_if_produce.ono", "E0412"),
        ("e0410_abstract_bool.ono", "E0410"),
        ("e0413_div_by_zero.ono", "E0413"),
    ]
}

#[test]
fn negative_type_families_check_and_build_no_emit() {
    let base = root().join("tests/e2e/negative");
    for (name, code) in type_error_cases() {
        let path = base.join(name);
        assert!(
            path.is_file(),
            "missing negative fixture {}",
            path.display()
        );
        let (c, _, stderr) = run_cli(&["check", path.to_str().unwrap()]);
        assert_eq!(
            c,
            1,
            "check should reject {} with {code}: {stderr}",
            path.display()
        );
        assert!(
            stderr.contains(code),
            "expected {code} in diagnostics for {}: {stderr}",
            path.display()
        );

        let out = tmp_dir(&format!("neg-{}", name.replace('.', "_")));
        let (b, _, berr) = run_cli(&[
            "build",
            path.to_str().unwrap(),
            "--out",
            out.to_str().unwrap(),
        ]);
        assert_eq!(
            b,
            1,
            "build should reject {} with {code}: {berr}",
            path.display()
        );
        assert!(
            berr.contains(code),
            "build stderr should include {code} for {}: {berr}",
            path.display()
        );
        let stem = path.file_stem().unwrap().to_str().unwrap();
        assert!(
            !out.join(format!("{stem}.mjs")).exists(),
            "type-dirty build must not emit .mjs for {}",
            path.display()
        );
    }
}

#[test]
fn negative_e0501_import_cycle() {
    let path = root().join("tests/e2e/negative/cycle/a.ono");
    let (c, _, stderr) = run_cli(&["check", path.to_str().unwrap()]);
    assert_eq!(c, 1, "cycle should fail check: {stderr}");
    assert!(
        stderr.contains("E0501"),
        "expected E0501 for cycle: {stderr}"
    );
    let out = tmp_dir("cycle");
    let (b, _, berr) = run_cli(&[
        "build",
        path.to_str().unwrap(),
        "--out",
        out.to_str().unwrap(),
    ]);
    assert_eq!(b, 1, "cycle should fail build: {berr}");
    assert!(berr.contains("E0501"), "build should report E0501: {berr}");
    assert!(!out.join("a.mjs").exists());
}

// ── Dirty gates (lex/parse) ───────────────────────────────────────────

#[test]
fn dirty_lex_parse_fmt_never_rewrites_build_writes_nothing() {
    let cases = [
        root().join("tests/e2e/negative/lex_dirty.ono"),
        root().join("tests/e2e/negative/parse_dirty.ono"),
    ];
    for path in cases {
        let before = std::fs::read(&path).unwrap();
        let (fc, _, ferr) = run_cli(&["fmt", path.to_str().unwrap()]);
        assert_eq!(
            fc,
            1,
            "fmt dirty should exit 1 for {}: {ferr}",
            path.display()
        );
        let after = std::fs::read(&path).unwrap();
        assert_eq!(
            before,
            after,
            "fmt must not rewrite dirty {}",
            path.display()
        );

        let (cc, _, cerr) = run_cli(&["check", path.to_str().unwrap()]);
        assert_eq!(
            cc,
            1,
            "check dirty should exit 1 for {}: {cerr}",
            path.display()
        );

        let out = tmp_dir(&format!(
            "dirty-{}",
            path.file_stem().unwrap().to_str().unwrap()
        ));
        let marker = out.join("marker");
        std::fs::write(&marker, b"x").unwrap();
        let (bc, _, berr) = run_cli(&[
            "build",
            path.to_str().unwrap(),
            "--out",
            out.to_str().unwrap(),
        ]);
        assert_eq!(
            bc,
            1,
            "build dirty should exit 1 for {}: {berr}",
            path.display()
        );
        let stem = path.file_stem().unwrap().to_str().unwrap();
        assert!(
            !out.join(format!("{stem}.mjs")).exists(),
            "build must not emit for dirty {}",
            path.display()
        );
        assert_eq!(std::fs::read(&marker).unwrap(), b"x");
    }
}

#[test]
fn corpus_err_dirty_gates_sample() {
    // Full corpus/err is snapshot-tested by tests/corpus.rs. Here we pin the
    // cross-tool dirty gate on a representative sample + assert no silent fmt.
    let sample: Vec<PathBuf> = corpus_err_all().into_iter().take(12).collect();
    assert!(sample.len() >= 12, "corpus/err should have many files");
    for path in sample {
        let before = std::fs::read(&path).unwrap();
        let (fc, _, _) = run_cli(&["fmt", path.to_str().unwrap()]);
        assert_eq!(fc, 1, "fmt dirty: {}", path.display());
        assert_eq!(
            before,
            std::fs::read(&path).unwrap(),
            "fmt rewrote {}",
            path.display()
        );
        let (cc, _, cerr) = run_cli(&["check", path.to_str().unwrap()]);
        assert_eq!(cc, 1, "check dirty {}: {cerr}", path.display());
        let out = tmp_dir(&format!(
            "cerr-{}",
            path.file_stem().unwrap().to_str().unwrap()
        ));
        let (bc, _, _) = run_cli(&[
            "build",
            path.to_str().unwrap(),
            "--out",
            out.to_str().unwrap(),
        ]);
        assert_eq!(bc, 1, "build dirty: {}", path.display());
        let stem = path.file_stem().unwrap().to_str().unwrap();
        assert!(!out.join(format!("{stem}.mjs")).exists());
    }
}

// ── CLI exit 2 ────────────────────────────────────────────────────────

#[test]
fn cli_usage_and_io_exit_two() {
    assert_eq!(run_cli(&["check"]).0, 2);
    assert_eq!(run_cli(&["fmt"]).0, 2);
    assert_eq!(run_cli(&["build"]).0, 2);
    assert_eq!(run_cli(&["check", "/no/such/m7.ono"]).0, 2);
    assert_eq!(run_cli(&["fmt", "/no/such/m7.ono"]).0, 2);
    assert_eq!(
        run_cli(&["build", "/no/such/m7.ono", "--out", "/tmp/m7-none"]).0,
        2
    );

    // non-utf8
    let dir = tmp_dir("nonutf8");
    let bad = dir.join("bin.ono");
    std::fs::write(&bad, [0xFF, 0xFE, 0x00, 0x41]).unwrap();
    let (c, _, err) = run_cli(&["check", bad.to_str().unwrap()]);
    assert_eq!(c, 2, "non-utf8 check: {err}");
    let (f, _, ferr) = run_cli(&["fmt", bad.to_str().unwrap()]);
    assert_eq!(f, 2, "non-utf8 fmt: {ferr}");
    let out = tmp_dir("nonutf8-out");
    let (b, _, berr) = run_cli(&[
        "build",
        bad.to_str().unwrap(),
        "--out",
        out.to_str().unwrap(),
    ]);
    assert_eq!(b, 2, "non-utf8 build: {berr}");
}

// ── Cross-tool invariants ─────────────────────────────────────────────

#[test]
fn fmt_then_check_closed_programs() {
    // Format (rewrite) a copy, then check still clean.
    let samples = [
        root().join("tests/build_programs/list_map.ono"),
        root().join("tests/e2e/positive/adt_match.ono"),
        root().join("tests/fixtures/spec17.ono"),
    ];
    for src in samples {
        let dir = tmp_dir(&format!(
            "fmtchk-{}",
            src.file_stem().unwrap().to_str().unwrap()
        ));
        let copy = dir.join(src.file_name().unwrap());
        std::fs::copy(&src, &copy).unwrap();
        // Intentionally dirty spacing then fmt rewrite.
        let text = std::fs::read_to_string(&copy).unwrap();
        // Only rewrite if we can make a non-canonical variant safely: write
        // with double blank at end is still valid; fmt should normalize.
        std::fs::write(&copy, format!("{text}\n")).unwrap();
        let (fc, _, ferr) = run_cli(&["fmt", copy.to_str().unwrap()]);
        assert_eq!(fc, 0, "fmt rewrite {}: {ferr}", copy.display());
        assert_check_clean(&copy);
    }
}

#[test]
fn fmt_then_build_then_node_build_programs() {
    let src = root().join("tests/build_programs/question.ono");
    let dir = tmp_dir("fmt-build-node");
    let copy = dir.join("question.ono");
    std::fs::copy(&src, &copy).unwrap();
    let (fc, _, ferr) = run_cli(&["fmt", copy.to_str().unwrap()]);
    assert_eq!(fc, 0, "fmt: {ferr}");
    let out = dir.join("out");
    assert_build_clean(&copy, &out);
    assert_node_main(&out.join("question.mjs"));
}

#[test]
fn check_clean_implies_build_for_closed() {
    let paths = [
        root().join("tests/build_programs/match_demo.ono"),
        root().join("tests/e2e/positive/async_task.ono"),
        root().join("tests/fixtures/spec_2_4_leading_pipe_type.ono"),
    ];
    for path in paths {
        assert_check_clean(&path);
        let out = tmp_dir(&format!(
            "chkbuild-{}",
            path.file_stem().unwrap().to_str().unwrap()
        ));
        assert_build_clean(&path, &out);
    }
}

#[test]
fn type_dirty_parse_clean_fmt_may_format_r_m7_2() {
    // R-M7-2: fmt is syntax-only; type-dirty parse-clean may format.
    let dir = tmp_dir("type-dirty-fmt");
    let copy = dir.join("e0300.ono");
    // Non-canonical spacing so fmt actually rewrites.
    std::fs::write(&copy, b"function f(unused: Int):Int{
  unused
\n  missing\n}\n").unwrap();
    let before = std::fs::read(&copy).unwrap();
    let (fc, _, ferr) = run_cli(&["fmt", copy.to_str().unwrap()]);
    assert_eq!(fc, 0, "type-dirty parse-clean may format (R-M7-2): {ferr}");
    let after = std::fs::read(&copy).unwrap();
    assert_ne!(before, after, "expected fmt to rewrite spacing");
    // build still refuses
    let out = dir.join("out");
    let (bc, _, berr) = run_cli(&[
        "build",
        copy.to_str().unwrap(),
        "--out",
        out.to_str().unwrap(),
    ]);
    assert_eq!(bc, 1, "build must refuse type-dirty: {berr}");
    assert!(berr.contains("E0300"), "{berr}");
    assert!(!out.join("e0300.mjs").exists());
}

#[test]
fn stdlib_export_alignment_still_holds() {
    // Pure std packages are lib/std/*.ono; exports live there.
    let pairs = [
        ("std/ono/list", &["map", "filter", "fold", "length", "find"][..]),
        ("std/ono/result", &["map", "mapErr"][..]),
        ("std/ono/asyncresult", &["map", "mapErr"][..]),
        ("std/ono/uint", &["fromInt", "from", "toInt"][..]),
        ("std/ono/bytes", &["empty", "length", "concat"][..]),
        ("std/ono/u8", &["fromInt", "toInt"][..]),
        ("std/ono/refine", &["intInRange", "uintInRange"][..]),
    ];
    for (mod_path, names) in pairs {
        let file = root().join("lib").join(format!("{mod_path}.ono"));
        let text = std::fs::read_to_string(&file).unwrap_or_else(|e| {
            panic!("missing {}: {e}", file.display());
        });
        for name in names {
            let ok = text.contains(&format!("export function {name}"))
                || text.contains(&format!("export let {name}"));
            assert!(ok, "export `{name}` not found in {}", file.display());
        }
    }
}

// ── Inventory completeness ────────────────────────────────────────────

#[test]
fn negative_inventory_covers_required_families() {
    let base = root().join("tests/e2e/negative");
    for (name, _) in type_error_cases() {
        assert!(
            base.join(name).is_file(),
            "missing on-disk negative fixture: {name}"
        );
    }
    assert!(base.join("cycle/a.ono").is_file());
    assert!(base.join("cycle/b.ono").is_file());
    assert!(base.join("lex_dirty.ono").is_file());
    assert!(base.join("parse_dirty.ono").is_file());
}

#[test]
fn positive_feature_gap_programs_present() {
    let base = root().join("tests/e2e/positive");
    for name in [
        "adt_match.ono",
        "async_task.ono",
        "pipes_labels.ono",
        "extern_bind.ono",
    ] {
        assert!(base.join(name).is_file(), "missing positive: {name}");
    }
    // Feature coverage also via build_programs:
    assert!(root().join("tests/build_programs/question.ono").is_file());
    assert!(root().join("tests/build_programs/list_map.ono").is_file());
    assert!(root().join("tests/build_programs/tail_sum.ono").is_file());
    assert!(root().join("tests/build_programs/useAbs.ono").is_file());
    assert!(root().join("tests/build_programs/multi_main.ono").is_file());
    assert!(root().join("tests/fixtures/spec17.ono").is_file());
}
