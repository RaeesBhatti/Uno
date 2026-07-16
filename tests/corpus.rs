//! Spec-derived corpus harness (PLAN.md: M2 test infrastructure).
//!
//! Convention:
//! - `tests/corpus/ok/*.ono` must come through the pipeline with ZERO
//!   diagnostics.
//! - `tests/corpus/err/*.ono` must produce at least one diagnostic; the full
//!   rendered stderr block is snapshot-tested (review with `cargo insta
//!   review`, or `INSTA_UPDATE=always cargo test` to accept in bulk).
//!
//! Adding coverage = dropping a file into ok/ or err/ — no new Rust. The
//! pipeline is lex-only today; when the parser (M2) and checker (M4) land,
//! extend `pipeline` and every corpus file exercises the new phase too.

use ono::diag::{Diagnostic, FileId, SourceFile};
use ono::lexer;

/// The compile pipeline under test, in one place so later milestones extend
/// it once. Snapshots render against the bare file name (never the absolute
/// path) so they are machine-independent.
fn pipeline(name: &str, text: String) -> (SourceFile, Vec<Diagnostic>) {
    let file = SourceFile::new(FileId(0), name.into(), text);
    let out = lexer::lex(&file);
    (file, out.diagnostics)
}

/// All `.ono` files under `tests/corpus/<dir>`, sorted for deterministic
/// ordering. An empty or missing directory is a harness bug, not a pass.
fn corpus_files(dir: &str) -> Vec<std::path::PathBuf> {
    let root = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("tests/corpus")
        .join(dir);
    let mut files: Vec<_> = std::fs::read_dir(&root)
        .unwrap_or_else(|e| panic!("cannot read corpus dir {}: {e}", root.display()))
        .map(|entry| entry.expect("corpus dir entry").path())
        .filter(|p| p.extension().is_some_and(|ext| ext == "ono"))
        .collect();
    files.sort();
    assert!(
        !files.is_empty(),
        "corpus dir {} has no .ono files",
        root.display()
    );
    files
}

fn file_name(path: &std::path::Path) -> &str {
    path.file_name()
        .and_then(|n| n.to_str())
        .expect("corpus file names are UTF-8")
}

#[test]
fn corpus_ok_files_produce_zero_diagnostics() {
    for path in corpus_files("ok") {
        let text = std::fs::read_to_string(&path).expect("read corpus file");
        let (file, diags) = pipeline(file_name(&path), text);
        assert!(
            diags.is_empty(),
            "{}: expected zero diagnostics, got {}:\n{}",
            path.display(),
            diags.len(),
            diags.iter().map(|d| file.render(d)).collect::<String>()
        );
    }
}

#[test]
fn corpus_err_files_snapshot_their_diagnostics() {
    for path in corpus_files("err") {
        let name = file_name(&path);
        let stem = path
            .file_stem()
            .and_then(|s| s.to_str())
            .expect("corpus file names are UTF-8");
        let text = std::fs::read_to_string(&path).expect("read corpus file");
        let (file, diags) = pipeline(name, text);
        assert!(
            !diags.is_empty(),
            "{}: expected diagnostics, but it came through clean — \
             if that is now correct, move it to corpus/ok/",
            path.display()
        );
        let rendered: String = diags.iter().map(|d| file.render(d)).collect();
        insta::assert_snapshot!(stem, rendered);
    }
}
