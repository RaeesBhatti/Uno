//! Spec-derived corpus harness (PLAN.md: M2 test infrastructure).
//!
//! Convention:
//! - `tests/corpus/ok/*.uno` must come through the pipeline with ZERO
//!   diagnostics.
//! - `tests/corpus/err/*.uno` must produce at least one diagnostic; the full
//!   rendered stderr block is snapshot-tested (review with `cargo insta
//!   review`, or `INSTA_UPDATE=always cargo test` to accept in bulk).
//!
//! Adding coverage = dropping a file into ok/ or err/ — no new Rust. The
//! pipeline is lex + parse today (phase gate R-M2-21); when the checker (M4)
//! lands, extend `pipeline` and every corpus file exercises the new phase too.

use uno::diag::{Diagnostic, FileId, SourceFile};
use uno::lexer;
use uno::parser;

/// Stack size for corpus pipeline runs. Parser frames at depth 500 exceed
/// the default ~2 MiB test-thread stack. Mirrors `src/main.rs`'s dedicated
/// 64 MiB thread — the harness must give the pipeline the same stack the
/// real binary guarantees.
const BIG_STACK: usize = 64 * 1024 * 1024;

/// Run `f` on a thread with a large stack; panics propagate to the caller.
fn on_big_stack<F, R>(name: &str, f: F) -> R
where
    F: FnOnce() -> R + Send + 'static,
    R: Send + 'static,
{
    std::thread::Builder::new()
        .name(name.into())
        .stack_size(BIG_STACK)
        .spawn(f)
        .unwrap_or_else(|e| panic!("failed to spawn {name} thread: {e}"))
        .join()
        .unwrap_or_else(|e| std::panic::resume_unwind(e))
}

/// The compile pipeline under test, in one place so later milestones extend
/// it once. Snapshots render against the bare file name (never the absolute
/// path) so they are machine-independent.
///
/// Phase gate R-M2-21: lex first; if any lex diagnostics, return them without
/// parsing. Only lex-clean streams are parsed.
fn pipeline(name: &str, text: String) -> (SourceFile, Vec<Diagnostic>) {
    let file = SourceFile::new(uno::diag::SourceFileInput {
        id: FileId(0),
        name: name.into(),
        text: text,
    })
    .expect("corpus source must fit");
    let lexed = lexer::lex(&file);
    if !lexed.diagnostics().is_empty() {
        return (file, lexed.diagnostics().to_vec());
    }
    let parsed = parser::parse(&file, lexed).expect("parse input must be clean and origin-matched");
    (file, parsed.diagnostics().to_vec())
}

/// All `.uno` files under `tests/corpus/<dir>`, sorted for deterministic
/// ordering. An empty or missing directory is a harness bug, not a pass.
fn corpus_files(dir: &str) -> Vec<std::path::PathBuf> {
    let root = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("tests/corpus")
        .join(dir);
    let mut files: Vec<_> = std::fs::read_dir(&root)
        .unwrap_or_else(|e| panic!("cannot read corpus dir {}: {e}", root.display()))
        .map(|entry| entry.expect("corpus dir entry").path())
        .filter(|p| p.extension().is_some_and(|ext| ext == "uno"))
        .collect();
    files.sort();
    assert!(
        !files.is_empty(),
        "corpus dir {} has no .uno files",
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
    on_big_stack("corpus-ok", || {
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
    });
}

#[test]
fn corpus_err_files_snapshot_their_diagnostics() {
    on_big_stack("corpus-err", || {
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
    });
}
