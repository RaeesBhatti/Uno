//! The `ono` CLI: `check` | `fmt` | `build`.
//!
//! Exit-code contract (PLAN.md, M1): 0 = the command actually did its job;
//! 1 = diagnostics; 2 = usage / IO / not-implemented. With multiple files,
//! ALL files are processed and the exit code is the maximum severity.
//! `fmt` and `build` do not pretend (CLAUDE.md law 4): until M3/M6 they say
//! so on stderr and exit 2 — exit 0 with no output would be a fake success.

use std::io::{self, Write};

use crate::diag::{FileId, SourceFile};
use crate::lexer;
use crate::parser;

const USAGE: &str = "usage: ono <check|fmt|build> <file.ono>...";

/// Per-file cap on RENDERED diagnostics (spec-silent CLI decision,
/// DECISIONS.md): a pathological input (a minified .js pasted as .ono) can
/// carry thousands of errors on one line, and rendering them all makes
/// `check` appear to hang. The true total always appears in the
/// `{path}: N error(s)` line and drives the exit code.
const MAX_RENDERED_DIAGNOSTICS: usize = 20;

/// Run the CLI. Testable directly (unit + integration tests drive this);
/// `main` is a thin wrapper. Writer-failure policy: a broken pipe is
/// tolerated silently (`ono check … | head` must not panic or fail), but
/// any OTHER write failure to stdout or stderr is reported best-effort and
/// turns into exit 2 — a failed stdout write exiting 0 with no output would
/// be a fake success (law 4). The `CheckedWriter` wrapper records the first
/// non-broken-pipe failure; it is checked once here before returning.
pub fn run(args: &[String], stdout: &mut dyn Write, stderr: &mut dyn Write) -> i32 {
    let mut out = CheckedWriter::new(stdout);
    let mut err = CheckedWriter::new(stderr);
    let code = dispatch(args, &mut out, &mut err);
    match out.error.take().or_else(|| err.error.take()) {
        Some(e) => {
            // Best-effort: if stderr itself is the failed writer this write
            // fails too, but the exit code still tells the truth.
            let _ = writeln!(err.inner, "error: cannot write output: {e}");
            code.max(2)
        }
        None => code,
    }
}

/// Wraps a writer so `let _ = writeln!(…)` call sites stay simple while no
/// write failure is ever silently swallowed: broken pipes are deliberately
/// ignored, and the first failure of any other kind is recorded for `run` to
/// check once. After any failure the writer claims success so later writes
/// don't grind through a dead stream.
struct CheckedWriter<'a> {
    inner: &'a mut dyn Write,
    error: Option<io::Error>,
}

impl<'a> CheckedWriter<'a> {
    fn new(inner: &'a mut dyn Write) -> Self {
        CheckedWriter { inner, error: None }
    }
}

impl Write for CheckedWriter<'_> {
    fn write(&mut self, buf: &[u8]) -> io::Result<usize> {
        match self.inner.write(buf) {
            Ok(n) => Ok(n),
            Err(e) => {
                if e.kind() != io::ErrorKind::BrokenPipe && self.error.is_none() {
                    self.error = Some(e);
                }
                Ok(buf.len())
            }
        }
    }

    fn flush(&mut self) -> io::Result<()> {
        self.inner.flush()
    }
}

fn dispatch(args: &[String], stdout: &mut dyn Write, stderr: &mut dyn Write) -> i32 {
    match args.first().map(String::as_str) {
        None => {
            let _ = writeln!(stderr, "error: missing subcommand\n{USAGE}");
            2
        }
        Some("check") => check(&args[1..], stdout, stderr),
        Some("fmt") => {
            let _ = writeln!(stderr, "error: `ono fmt` is not implemented until M3");
            2
        }
        Some("build") => {
            let _ = writeln!(stderr, "error: `ono build` is not implemented until M6");
            2
        }
        Some(other) => {
            let _ = writeln!(stderr, "error: unknown subcommand `{other}`\n{USAGE}");
            2
        }
    }
}

fn check(files: &[String], stdout: &mut dyn Write, stderr: &mut dyn Write) -> i32 {
    if files.is_empty() {
        // A loop over zero files falling through to exit 0 would be the same
        // fake-success path that justifies fmt/build exiting 2 (law 4).
        let _ = writeln!(
            stderr,
            "error: `ono check` needs at least one input file\n{USAGE}"
        );
        return 2;
    }
    let mut exit = 0;
    for (i, path) in files.iter().enumerate() {
        // read_to_string yields clean errors for nonexistent files,
        // directories, and non-UTF-8 bytes alike — never a panic.
        match std::fs::read_to_string(path) {
            Err(e) => {
                let _ = writeln!(stderr, "error: cannot read `{path}`: {e}");
                exit = exit.max(2);
            }
            Ok(text) if exceeds_source_limit(text.len()) => {
                // Span offsets are u32. `SourceFile::new` asserts this
                // precondition at the construction boundary (DECISIONS.md);
                // this pre-check is the friendly user-facing exit-2 path so
                // a big file never reaches that assert.
                let _ = writeln!(
                    stderr,
                    "error: cannot read `{path}`: file exceeds the 4 GiB source limit"
                );
                exit = exit.max(2);
            }
            Ok(text) => {
                let file = SourceFile::new(FileId(i as u32), path.clone(), text);
                // Phase gate R-M2-21: parse only on lex-clean streams.
                let lexed = lexer::lex(&file);
                let diagnostics = if lexed.diagnostics.is_empty() {
                    parser::parse(&file, lexed).diagnostics
                } else {
                    lexed.diagnostics
                };
                if diagnostics.is_empty() {
                    let _ = writeln!(stdout, "{path}: ok");
                } else {
                    let total = diagnostics.len();
                    for d in diagnostics.iter().take(MAX_RENDERED_DIAGNOSTICS) {
                        let _ = write!(stderr, "{}", file.render(d));
                    }
                    if total > MAX_RENDERED_DIAGNOSTICS {
                        let _ = writeln!(
                            stderr,
                            "... and {} more errors",
                            total - MAX_RENDERED_DIAGNOSTICS
                        );
                    }
                    let _ = writeln!(stderr, "{path}: {total} error(s)");
                    exit = exit.max(1);
                }
            }
        }
    }
    // Honest reporting of the verification that exists (law 4).
    let _ = writeln!(
        stderr,
        "note: `ono check` currently lexes and parses only; typecheck not yet implemented"
    );
    exit
}

/// Source files must fit u32 span offsets. A file of `u32::MAX` bytes is the
/// largest whose every offset (including one-past-the-end at EOF) fits.
fn exceeds_source_limit(len: usize) -> bool {
    len > u32::MAX as usize
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn source_limit_boundary() {
        // Do NOT create a 4 GiB fixture — the guard function is the unit.
        assert!(!exceeds_source_limit(0));
        assert!(!exceeds_source_limit(u32::MAX as usize));
        assert!(exceeds_source_limit(u32::MAX as usize + 1));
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

    fn ok_fixture(name: &str) -> String {
        let path = std::env::temp_dir().join(name);
        std::fs::write(&path, "let x = 1\n").unwrap();
        path.to_str().unwrap().to_string()
    }

    #[test]
    fn failed_stdout_write_is_exit_2_not_fake_success() {
        // A clean file whose `ok` line cannot be written must NOT exit 0
        // having emitted nothing (law 4) — e.g. stdout redirected to a full
        // disk.
        let f = ok_fixture("ono_cli_failed_stdout.ono");
        let mut stdout = FailingWriter(io::ErrorKind::StorageFull);
        let mut stderr = Vec::new();
        let code = run(&["check".into(), f], &mut stdout, &mut stderr);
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
        let code = run(&["check".into(), f], &mut stdout, &mut stderr);
        assert_eq!(code, 0);
    }
}
