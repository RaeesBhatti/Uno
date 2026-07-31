//! The Ono compiler (spec: ono-spec.md, draft 0.8).
//!
//! M1–M6 surface: lexer, parser, formatter, type checker (`src/check/`),
//! ESM codegen (`src/codegen/`), diagnostics + §15-style renderer, and the
//! CLI driver. See PLAN.md.

// Exact compiler/tooling host: aarch64-apple-darwin only (M3-plan §2).
// Unsupported triples fail compilation rather than selecting a fallback.
#[cfg(not(all(target_arch = "aarch64", target_os = "macos", target_vendor = "apple")))]
compile_error!(
    "ono supports exactly aarch64-apple-darwin as the compiler/tooling host; other host triples are not first-party supported"
);

use std::io::Write;

pub mod ast;
pub mod check;
pub mod cli;
pub mod codegen;
pub mod diag;
pub mod fmt;
pub mod lexer;
pub mod lsp;
pub(crate) mod native;
pub(crate) mod operator;
pub mod parser;
pub mod token;
/// Managed-worker plumbing is crate-private (M3-plan §2.4 / AGENTS.md law 7).
///
/// ```compile_fail
/// use ono::worker::ManagedCliResult;
/// ```
///
/// ```compile_fail
/// use ono::worker::run_managed_cli;
/// ```
pub(crate) mod worker;

/// Closed CLI outcome set at the managed-worker boundary (R-M3-11).
///
/// Only Success (0), Diagnostics (1), and Refusal (2) are representable.
/// Arbitrary integers cannot be constructed or accepted by
/// [`run_with_managed_worker`].
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub enum CliExit {
    /// Command completed its job (exit 0).
    Success,
    /// Diagnostics or needs-formatting (exit 1).
    Diagnostics,
    /// Usage, IO, refusal, worker, or validation failure (exit 2).
    Refusal,
}

impl CliExit {
    /// Process exit code for this outcome (exhaustively 0, 1, or 2).
    pub const fn code(self) -> i32 {
        match self {
            CliExit::Success => 0,
            CliExit::Diagnostics => 1,
            CliExit::Refusal => 2,
        }
    }

    /// Convert a contract `i32` into the closed set. Only 0 and 1 map to
    /// non-refusal outcomes; every other value is [`CliExit::Refusal`].
    ///
    /// Prefer returning [`CliExit`] directly from work closures. This helper
    /// exists for boundaries that still produce raw codes (e.g. `cli::run`).
    pub const fn from_contract_code(code: i32) -> Self {
        match code {
            0 => CliExit::Success,
            1 => CliExit::Diagnostics,
            _ => CliExit::Refusal,
        }
    }
}

/// Binary-facing managed CLI entry (R-M3-11/13).
///
/// Runs `work` on the 64 MiB managed worker. The work closure returns only
/// the closed [`CliExit`] set — arbitrary `i32` outcomes are unrepresentable
/// at this boundary (AGENTS.md laws 1, 5, 7). Writes any single refusal line,
/// checked-flushes both channels, and returns only 0, 1, or 2.
///
/// ```compile_fail
/// // Arbitrary integer outcomes are rejected at the type boundary.
/// let _ = ono::run_with_managed_worker(
///     || 99,
///     &mut std::io::stdout(),
///     &mut std::io::stderr(),
/// );
/// ```
///
/// ```compile_fail
/// // i32-returning closures are not accepted.
/// let _ = ono::run_with_managed_worker(
///     || 0i32,
///     &mut std::io::stdout(),
///     &mut std::io::stderr(),
/// );
/// ```
pub fn run_with_managed_worker(
    work: impl FnOnce() -> CliExit + Send + 'static,
    stdout: &mut dyn Write,
    stderr: &mut dyn Write,
) -> i32 {
    // One schema: worker accepts `crate::CliExit` directly (AGENTS.md law 6).
    let result = worker::run_managed_cli(work);
    finish_managed_result(result, stdout, stderr)
}

/// Handle the outer managed-worker result: write any refusal line with checked
/// I/O, then checked-flush both channels before the process exits (R-M3-11).
/// Only `BrokenPipe` is tolerated on write or flush; every other failure
/// contributes exit 2. A non-`BrokenPipe` flush failure is reported best-effort
/// naming the channel and error, then one final checked stderr flush runs
/// (M3-plan §CLI / AGENTS.md law 4).
fn finish_managed_result(
    result: worker::ManagedCliResult,
    stdout: &mut dyn Write,
    stderr: &mut dyn Write,
) -> i32 {
    let (mut code, refusal) = result.into_exit();
    if let Some(msg) = refusal {
        if let Err(e) = writeln!(stderr, "{msg}") {
            if e.kind() != std::io::ErrorKind::BrokenPipe {
                code = 2;
            }
        }
    }
    let mut flush_failed = false;
    if let Err(e) = stdout.flush() {
        if e.kind() != std::io::ErrorKind::BrokenPipe {
            code = 2;
            flush_failed = true;
            // Best-effort report before the final stderr flush (R-M3-11).
            let _ = writeln!(stderr, "error: cannot flush stdout: {e}");
        }
    }
    if let Err(e) = stderr.flush() {
        if e.kind() != std::io::ErrorKind::BrokenPipe {
            code = 2;
            flush_failed = true;
            // Report naming the failed channel; the final flush below may
            // still succeed even when this first attempt failed.
            let _ = writeln!(stderr, "error: cannot flush stderr: {e}");
        }
    }
    if flush_failed {
        // One final checked stderr flush after any flush-error report.
        if let Err(e) = stderr.flush() {
            if e.kind() != std::io::ErrorKind::BrokenPipe {
                code = 2;
            }
        }
    }
    code
}

#[cfg(test)]
mod managed_facade_tests {
    use super::*;
    use std::io;
    use std::sync::{Arc, Mutex};

    /// Controllable writer: inject write and/or flush failures by kind.
    ///
    /// `flush_fail_times` limits how many flush calls fail when `flush_fail`
    /// is set (0 = never; `usize::MAX` = every call). Remaining flushes
    /// succeed so the final post-report stderr flush can be observed.
    struct ControllableWriter {
        write_fail: Option<io::ErrorKind>,
        flush_fail: Option<io::ErrorKind>,
        flush_fail_times: usize,
        writes: Arc<Mutex<Vec<Vec<u8>>>>,
        flush_count: Arc<Mutex<usize>>,
    }

    impl ControllableWriter {
        fn new(
            write_fail: Option<io::ErrorKind>,
            flush_fail: Option<io::ErrorKind>,
        ) -> (Self, Arc<Mutex<Vec<Vec<u8>>>>, Arc<Mutex<usize>>) {
            Self::with_flush_times(write_fail, flush_fail, usize::MAX)
        }

        fn with_flush_times(
            write_fail: Option<io::ErrorKind>,
            flush_fail: Option<io::ErrorKind>,
            flush_fail_times: usize,
        ) -> (Self, Arc<Mutex<Vec<Vec<u8>>>>, Arc<Mutex<usize>>) {
            let writes = Arc::new(Mutex::new(Vec::new()));
            let flush_count = Arc::new(Mutex::new(0usize));
            (
                ControllableWriter {
                    write_fail,
                    flush_fail,
                    flush_fail_times,
                    writes: Arc::clone(&writes),
                    flush_count: Arc::clone(&flush_count),
                },
                writes,
                flush_count,
            )
        }
    }

    impl Write for ControllableWriter {
        fn write(&mut self, buf: &[u8]) -> io::Result<usize> {
            if let Some(kind) = self.write_fail {
                if kind == io::ErrorKind::WriteZero {
                    return Ok(0);
                }
                return Err(io::Error::new(kind, "injected write failure"));
            }
            self.writes.lock().unwrap().push(buf.to_vec());
            Ok(buf.len())
        }

        fn flush(&mut self) -> io::Result<()> {
            let n = {
                let mut c = self.flush_count.lock().unwrap();
                *c += 1;
                *c
            };
            if let Some(kind) = self.flush_fail {
                if n <= self.flush_fail_times {
                    return Err(io::Error::new(kind, "injected flush failure"));
                }
            }
            Ok(())
        }
    }

    #[test]
    fn facade_maps_closed_cli_exit_only() {
        let (mut out, _, _) = ControllableWriter::new(None, None);
        let (mut err, _, _) = ControllableWriter::new(None, None);
        assert_eq!(
            run_with_managed_worker(|| CliExit::Success, &mut out, &mut err),
            0
        );
        assert_eq!(
            run_with_managed_worker(|| CliExit::Diagnostics, &mut out, &mut err),
            1
        );
        assert_eq!(
            run_with_managed_worker(|| CliExit::Refusal, &mut out, &mut err),
            2
        );
        // Exhaustive closed set: only three variants, codes 0/1/2.
        assert_eq!(CliExit::Success.code(), 0);
        assert_eq!(CliExit::Diagnostics.code(), 1);
        assert_eq!(CliExit::Refusal.code(), 2);
        assert_eq!(CliExit::from_contract_code(99), CliExit::Refusal);
    }

    #[test]
    fn spawn_refusal_writes_and_flushes_both_channels() {
        worker::inject_spawn_failure_for_test();
        let (mut out, _, out_flushes) = ControllableWriter::new(None, None);
        let (mut err, writes, err_flushes) = ControllableWriter::new(None, None);
        let code = run_with_managed_worker(|| CliExit::Success, &mut out, &mut err);
        assert_eq!(code, 2);
        let written = writes.lock().unwrap();
        let joined = written
            .iter()
            .map(|b| String::from_utf8_lossy(b))
            .collect::<String>();
        assert!(
            joined.contains("cannot start worker thread")
                && joined.contains("injected spawn failure"),
            "{joined}"
        );
        assert_eq!(*out_flushes.lock().unwrap(), 1, "stdout must be flushed");
        assert_eq!(*err_flushes.lock().unwrap(), 1, "stderr must be flushed");
    }

    #[test]
    fn panic_refusal_writes_and_flushes_both_channels() {
        worker::inject_panic_for_test("boom");
        let (mut out, _, out_flushes) = ControllableWriter::new(None, None);
        let (mut err, writes, err_flushes) = ControllableWriter::new(None, None);
        let code = run_with_managed_worker(|| CliExit::Success, &mut out, &mut err);
        assert_eq!(code, 2);
        let written = writes.lock().unwrap();
        let joined = written
            .iter()
            .map(|b| String::from_utf8_lossy(b))
            .collect::<String>();
        assert!(
            joined.contains("internal error") && joined.contains("boom"),
            "{joined}"
        );
        assert_eq!(*out_flushes.lock().unwrap(), 1);
        assert_eq!(*err_flushes.lock().unwrap(), 1);
    }

    #[test]
    fn write_zero_on_refusal_is_exit_two_not_silent() {
        worker::inject_spawn_failure_for_test();
        let (mut out, _, out_flushes) = ControllableWriter::new(None, None);
        let (mut err, _, err_flushes) =
            ControllableWriter::new(Some(io::ErrorKind::WriteZero), None);
        let code = run_with_managed_worker(|| CliExit::Success, &mut out, &mut err);
        assert_eq!(code, 2, "WriteZero on refusal write must contribute exit 2");
        assert_eq!(*out_flushes.lock().unwrap(), 1);
        assert_eq!(*err_flushes.lock().unwrap(), 1);
    }

    #[test]
    fn eio_write_failure_on_refusal_is_exit_two() {
        worker::inject_spawn_failure_for_test();
        let (mut out, _, out_flushes) = ControllableWriter::new(None, None);
        let (mut err, _, err_flushes) = ControllableWriter::new(Some(io::ErrorKind::Other), None);
        let code = run_with_managed_worker(|| CliExit::Success, &mut out, &mut err);
        assert_eq!(code, 2);
        assert_eq!(*out_flushes.lock().unwrap(), 1);
        assert_eq!(*err_flushes.lock().unwrap(), 1);
    }

    #[test]
    fn broken_pipe_on_refusal_write_is_tolerated() {
        worker::inject_spawn_failure_for_test();
        let (mut out, _, out_flushes) = ControllableWriter::new(None, None);
        let (mut err, _, err_flushes) =
            ControllableWriter::new(Some(io::ErrorKind::BrokenPipe), None);
        let code = run_with_managed_worker(|| CliExit::Success, &mut out, &mut err);
        assert_eq!(code, 2);
        assert_eq!(*out_flushes.lock().unwrap(), 1);
        assert_eq!(*err_flushes.lock().unwrap(), 1);
    }

    #[test]
    fn eio_flush_failure_is_exit_two() {
        // Stdout flush fails; stderr remains writable so the report lands and
        // the final checked stderr flush runs (R-M3-11 / law 4).
        let (mut out, _, out_flushes) = ControllableWriter::new(None, Some(io::ErrorKind::Other));
        let (mut err, err_writes, err_flushes) = ControllableWriter::new(None, None);
        let code = run_with_managed_worker(|| CliExit::Success, &mut out, &mut err);
        assert_eq!(
            code, 2,
            "non-BrokenPipe flush failure must contribute exit 2"
        );
        assert_eq!(*out_flushes.lock().unwrap(), 1);
        // Initial stderr flush + final post-report flush.
        assert_eq!(*err_flushes.lock().unwrap(), 2);
        let joined = err_writes
            .lock()
            .unwrap()
            .iter()
            .map(|b| String::from_utf8_lossy(b))
            .collect::<String>();
        assert!(
            joined.contains("cannot flush stdout") && joined.contains("injected flush failure"),
            "flush failure must be reported on stderr: {joined}"
        );
    }

    #[test]
    fn stderr_flush_failure_reports_then_final_flush() {
        // First stderr flush fails; report is attempted and one final flush
        // is performed (may succeed). Exit stays 2 (R-M3-11).
        let (mut out, _, out_flushes) = ControllableWriter::new(None, None);
        let (mut err, err_writes, err_flushes) = ControllableWriter::with_flush_times(
            None,
            Some(io::ErrorKind::Other),
            1, // only the first flush fails
        );
        let code = run_with_managed_worker(|| CliExit::Success, &mut out, &mut err);
        assert_eq!(code, 2);
        assert_eq!(*out_flushes.lock().unwrap(), 1);
        // First failing flush + final post-report flush.
        assert_eq!(*err_flushes.lock().unwrap(), 2);
        let joined = err_writes
            .lock()
            .unwrap()
            .iter()
            .map(|b| String::from_utf8_lossy(b))
            .collect::<String>();
        assert!(
            joined.contains("cannot flush stderr") && joined.contains("injected flush failure"),
            "stderr flush failure must be reported: {joined}"
        );
    }

    #[test]
    fn broken_pipe_flush_is_tolerated_on_success() {
        let (mut out, _, out_flushes) =
            ControllableWriter::new(None, Some(io::ErrorKind::BrokenPipe));
        let (mut err, err_writes, err_flushes) =
            ControllableWriter::new(None, Some(io::ErrorKind::BrokenPipe));
        let code = run_with_managed_worker(|| CliExit::Success, &mut out, &mut err);
        assert_eq!(code, 0);
        assert_eq!(*out_flushes.lock().unwrap(), 1);
        // BrokenPipe is not a reportable flush failure — no final extra flush.
        assert_eq!(*err_flushes.lock().unwrap(), 1);
        assert!(
            err_writes.lock().unwrap().is_empty(),
            "BrokenPipe must not emit a flush-error report"
        );
    }
}
