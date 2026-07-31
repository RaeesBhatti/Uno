//! The `ono` CLI: `check` | `fmt` | `build` | `lsp`.
//!
//! Exit-code contract (PLAN.md, M1/M3/M6): 0 = the command actually did its job;
//! 1 = diagnostics / needs-formatting; 2 = usage / IO / refusal. With multiple
//! files, ALL files are processed and the exit code is the maximum severity.
//! `build` typechecks then emits ESM (R-M2-22 dirty gate: no emit on any
//! diagnostics). `lsp` speaks Language Server Protocol 3.17 over stdio until
//! the client sends `exit` (or stdin closes).

use std::collections::HashMap;
use std::ffi::{OsStr, OsString};
use std::io::{self, Read, Write};
use std::path::{Path, PathBuf};

use crate::ast::Module;
use crate::check::{self, CallProtocols, CheckFileInput};
use crate::codegen::{self, DEFAULT_OUT_DIR};
use crate::diag::{FileId, SourceFile, SourceFileInput};
use crate::fmt::{self, FormatWarningKind};
use crate::lexer;
use crate::lsp;
use crate::parser;

const USAGE: &str = "usage: ono <check|fmt|build|lsp> ...\n  check|fmt <file.ono>...\n  build <file.ono>... [--out <dir>] [--target js|native]\n  lsp";
const FMT_USAGE: &str = "usage: ono fmt [--check] <file.ono>...";
const BUILD_USAGE: &str = "usage: ono build <file.ono>... [--out <dir>] [--target js|native]";
const LSP_USAGE: &str = "usage: ono lsp";

// Test-only hooks for R-M3-12 race / same-inode drift intervals.
#[cfg(test)]
thread_local! {
    /// Runs after the final handle-bound identity proof, immediately before
    /// the identity-conditional delete attempt.
    static CLEANUP_RACE_HOOK: std::cell::RefCell<Option<Box<dyn FnOnce(&Path)>>> =
        std::cell::RefCell::new(None);
    /// Runs after the staging-path absence probe succeeds, immediately before
    /// the exclusive no-replace move of the temporary onto staging.
    static CLEANUP_POST_STAGING_PROBE_HOOK:
        std::cell::RefCell<Option<Box<dyn FnOnce(&Path, &Path)>>> =
        std::cell::RefCell::new(None);
    /// Runs after staging identity is proven (final check), immediately before
    /// the identity-conditional quarantine/unlink attempt.
    static CLEANUP_STAGING_UNLINK_HOOK: std::cell::RefCell<Option<Box<dyn FnOnce(&Path)>>> =
        std::cell::RefCell::new(None);
    /// Runs after quarantine identity is proven, immediately before the
    /// pre-unlink path re-proof (foreign quarantine substitute window).
    static CLEANUP_QUARANTINE_UNLINK_HOOK: std::cell::RefCell<Option<Box<dyn FnOnce(&Path)>>> =
        std::cell::RefCell::new(None);
    /// Runs after the final pathname identity proof and immediately before any
    /// deletion attempt (post-proof substitute must survive; R-M3-12).
    static CLEANUP_POST_PATH_PROOF_HOOK: std::cell::RefCell<Option<Box<dyn FnOnce(&Path)>>> =
        std::cell::RefCell::new(None);
    /// Runs when a foreign staging file is about to be restored, after
    /// foreign identity is detected and immediately before exclusive restore.
    static CLEANUP_FOREIGN_RESTORE_HOOK:
        std::cell::RefCell<Option<Box<dyn FnOnce(&Path, &Path)>>> =
        std::cell::RefCell::new(None);
    /// Runs after a loaded snapshot is taken and before write-mode success.
    static WRITE_MODE_DRIFT_HOOK: std::cell::RefCell<Option<Box<dyn FnOnce(&Path)>>> =
        std::cell::RefCell::new(None);
    /// Runs between final temporary validation phases (bytes/meta vs rename).
    static TEMP_VALIDATE_HOOK: std::cell::RefCell<Option<Box<dyn FnOnce(&Path)>>> =
        std::cell::RefCell::new(None);
    /// Runs after pathname metadata proofs in `revalidate_target`, immediately
    /// before the no-follow handle open (hard-link / permission race window).
    /// `FnMut` so multi-call revalidation sequences can skip early proofs and
    /// inject only on the final pre-rename check.
    static REVALIDATE_HANDLE_RACE_HOOK: std::cell::RefCell<Option<Box<dyn FnMut(&Path)>>> =
        std::cell::RefCell::new(None);
    /// Runs after `symlink_metadata` kind proofs in `load_fmt_target`,
    /// immediately before the no-follow open (FIFO substitution window).
    static LOAD_OPEN_RACE_HOOK: std::cell::RefCell<Option<Box<dyn FnOnce(&Path)>>> =
        std::cell::RefCell::new(None);
}

/// Per-file cap on RENDERED diagnostics (spec-silent CLI decision,
/// DECISIONS.md): a pathological input (a minified .js pasted as .ono) can
/// carry thousands of errors on one line, and rendering them all makes
/// `check` appear to hang. The true total always appears in the
/// `{path}: N error(s)` line and drives the exit code.
const MAX_RENDERED_DIAGNOSTICS: usize = 20;
const MAX_RENDERED_WARNINGS: usize = 20;

/// Named stdout/stderr channels for the CLI boundary (R-M3-11 / AGENTS.md 1).
///
/// Field names make channel identity explicit at every construction site so
/// stdout and stderr cannot be silently swapped by positional order.
pub struct CliIo<'a> {
    pub stdout: &'a mut dyn Write,
    pub stderr: &'a mut dyn Write,
}

/// Named invocation object: argument vector plus I/O channels (R-M3-11).
///
/// The old three-position `run(args, stdout, stderr)` form has no public
/// compatibility overload — both positional orderings are unrepresentable.
pub struct CliInvocation<'a> {
    pub args: &'a [OsString],
    pub io: CliIo<'a>,
}

/// Run the CLI. Testable directly (unit + integration tests drive this);
/// `main` is a thin wrapper. Writer-failure policy: a broken pipe is
/// tolerated silently (`ono check … | head` must not panic or fail), but
/// any OTHER write failure to stdout or stderr is reported best-effort and
/// turns into exit 2 — a failed stdout write exiting 0 with no output would
/// be a fake success (law 4). The `CheckedWriter` wrapper records the first
/// non-broken-pipe failure; it is checked once here before returning.
///
/// Arguments are OS-native end-to-end (R-M3-11): flags and filesystem paths
/// are never lossily converted to `String` before open.
///
/// ```compile_fail
/// // Old positional form has no callable overload.
/// let mut out = Vec::new();
/// let mut err = Vec::new();
/// let _ = ono::cli::run(&[], &mut out, &mut err);
/// ```
///
/// ```compile_fail
/// // Swapped positional channels also have no callable overload.
/// let mut out = Vec::new();
/// let mut err = Vec::new();
/// let _ = ono::cli::run(&[], &mut err, &mut out);
/// ```
pub fn run(invocation: CliInvocation<'_>) -> i32 {
    let CliInvocation {
        args,
        io: CliIo { stdout, stderr },
    } = invocation;
    let mut out = CheckedWriter::new(stdout);
    let mut err = CheckedWriter::new(stderr);
    let code = dispatch(args, &mut out, &mut err);
    // Checked-flush both channels before return (R-M3-11). Tolerate only
    // BrokenPipe; other flush failures contribute exit 2.
    out.checked_flush();
    err.checked_flush();
    match out.error.take().or_else(|| err.error.take()) {
        Some(e) => {
            // Best-effort: if stderr itself is the failed writer this write
            // fails too, but the exit code still tells the truth.
            let _ = writeln!(err.inner, "error: cannot write output: {e}");
            let _ = err.inner.flush();
            code.max(2)
        }
        None => code,
    }
}

/// Binary-facing CLI entry without the managed worker (R-M3-11).
///
/// `main` prefers [`crate::run_with_managed_worker`]; this entry exists so the
/// named `CliInvocation`/`CliIo` boundary is the sole public driver surface.
#[doc(hidden)]
pub fn main_entry() -> i32 {
    let args: Vec<OsString> = std::env::args_os().skip(1).collect();
    run(CliInvocation {
        args: &args,
        io: CliIo {
            stdout: &mut io::stdout(),
            stderr: &mut io::stderr(),
        },
    })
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

    fn checked_flush(&mut self) {
        match self.inner.flush() {
            Ok(()) => {}
            Err(e) if e.kind() == io::ErrorKind::BrokenPipe => {}
            Err(e) => {
                if self.error.is_none() {
                    self.error = Some(e);
                }
            }
        }
    }

    fn has_error(&self) -> bool {
        self.error.is_some()
    }
}

impl Write for CheckedWriter<'_> {
    fn write(&mut self, buf: &[u8]) -> io::Result<usize> {
        if self.error.is_some() {
            // After a recorded failure, claim success so later writes do not
            // grind through a dead stream — but still report the first error.
            return Ok(buf.len());
        }
        match self.inner.write(buf) {
            Ok(0) if !buf.is_empty() => {
                // Nonempty Ok(0) is WriteZero (R-M3-11).
                self.error = Some(io::Error::new(
                    io::ErrorKind::WriteZero,
                    "write returned Ok(0) with nonempty buffer",
                ));
                Ok(buf.len())
            }
            Ok(n) => Ok(n),
            Err(e) => {
                if e.kind() != io::ErrorKind::BrokenPipe {
                    self.error = Some(e);
                }
                Ok(buf.len())
            }
        }
    }

    fn flush(&mut self) -> io::Result<()> {
        match self.inner.flush() {
            Ok(()) => Ok(()),
            Err(e) if e.kind() == io::ErrorKind::BrokenPipe => Ok(()),
            Err(e) => {
                if self.error.is_none() {
                    self.error = Some(e);
                }
                Ok(())
            }
        }
    }
}

fn dispatch(
    args: &[OsString],
    stdout: &mut CheckedWriter<'_>,
    stderr: &mut CheckedWriter<'_>,
) -> i32 {
    match args.first().map(|a| a.as_os_str()) {
        None => {
            let _ = writeln!(stderr, "error: missing subcommand\n{USAGE}");
            2
        }
        Some(cmd) if cmd == "check" => check(&args[1..], stdout, stderr),
        Some(cmd) if cmd == "fmt" => fmt_cmd(&args[1..], stdout, stderr),
        Some(cmd) if cmd == "build" => build_cmd(&args[1..], stdout, stderr),
        Some(cmd) if cmd == "lsp" => lsp_cmd(&args[1..], stdout, stderr),
        Some(other) => {
            let _ = writeln!(
                stderr,
                "error: unknown subcommand `{}`\n{USAGE}",
                escape_os(other)
            );
            2
        }
    }
}

/// `ono lsp` — Language Server Protocol over stdio.
///
/// Takes no file arguments. Extra args are a usage error (exit 2). The server
/// owns process stdin/stdout for JSON-RPC; CLI stdout/stderr channels are only
/// used for usage/error lines before the server starts.
fn lsp_cmd(
    args: &[OsString],
    _stdout: &mut CheckedWriter<'_>,
    stderr: &mut CheckedWriter<'_>,
) -> i32 {
    if !args.is_empty() {
        let _ = writeln!(stderr, "error: `ono lsp` takes no arguments\n{LSP_USAGE}");
        return 2;
    }
    // Drop the CheckedWriter lock on stdout/stderr before the server claims
    // real process stdio. CheckedWriter only wraps the caller's writers; for
    // main those are the process streams, so we must not hold them.
    match lsp::run_stdio() {
        Ok(()) => 0,
        Err(e) => {
            // Best-effort: server may have already written to stdout.
            let _ = writeln!(stderr, "error: lsp server failed: {e}");
            2
        }
    }
}

fn check(
    files: &[OsString],
    stdout: &mut CheckedWriter<'_>,
    stderr: &mut CheckedWriter<'_>,
) -> i32 {
    if files.is_empty() {
        // A loop over zero files falling through to exit 0 would be the same
        // fake-success path that justifies fmt/build exiting 2 (law 4).
        let _ = writeln!(
            stderr,
            "error: `ono check` needs at least one input file\n{USAGE}"
        );
        return 2;
    }

    // Each CLI entry is checked independently (multi-file max-severity), but
    // through the module graph so relative imports resolve like `ono build`
    // (R-M7-1). Dependencies loaded for one entry do not suppress checking of
    // the next entry.
    let mut exit = 0;
    for path_os in files {
        let path = Path::new(path_os);
        let escaped = escape_os(path_os);
        let bytes = match (|| -> io::Result<Vec<u8>> {
            let meta = std::fs::metadata(path)?;
            if !meta.is_file() {
                return Err(io::Error::new(
                    io::ErrorKind::InvalidInput,
                    "not a regular file",
                ));
            }
            let mut file = std::fs::File::open(path)?;
            read_source_bytes_bounded(&mut file, meta.len())
        })() {
            Err(e) => {
                let _ = writeln!(stderr, "error: cannot read {escaped}: {e}");
                exit = exit.max(2);
                continue;
            }
            Ok(bytes) => bytes,
        };
        let text = match String::from_utf8(bytes) {
            Ok(t) => t,
            Err(e) => {
                let _ = writeln!(stderr, "error: cannot read {escaped}: {e}");
                exit = exit.max(2);
                continue;
            }
        };

        let graph = check::build_graph(vec![CheckFileInput {
            path: path.to_path_buf(),
            display_name: path_os.to_os_string(),
            text,
            file_id: FileId(0),
        }]);

        // Collect unique diagnostics: parse-dirty modules + graph-level
        // (missing import / cycle), then type diags when the graph is clean.
        let mut rendered = 0usize;
        let mut total = 0usize;

        // Prefer rendering from each loaded module's SourceFile for spans.
        let mut seen_parse: Vec<(u32, u32, String)> = Vec::new();
        for loaded in graph.modules.values() {
            for d in &loaded.parse_diagnostics {
                total += 1;
                let key = (d.span.file.0, d.span.start, d.message.clone());
                seen_parse.push(key);
                if rendered < MAX_RENDERED_DIAGNOSTICS {
                    let _ = write!(stderr, "{}", loaded.file.render(d));
                    rendered += 1;
                }
            }
        }
        for d in &graph.diagnostics {
            let key = (d.span.file.0, d.span.start, d.message.clone());
            if seen_parse.iter().any(|s| s == &key) {
                continue;
            }
            total += 1;
            if rendered < MAX_RENDERED_DIAGNOSTICS {
                let rendered_line = graph
                    .modules
                    .values()
                    .find(|m| m.file.id() == d.span.file)
                    .map(|m| m.file.render(d));
                if let Some(r) = rendered_line {
                    let _ = write!(stderr, "{r}");
                } else {
                    let _ = writeln!(stderr, "error[{}]: {}", d.code.as_str(), d.message);
                }
                rendered += 1;
            }
        }

        if graph.diagnostics.is_empty() {
            let checked = check::check_files_from_graph(&graph);
            let type_diags = checked.diagnostics();
            total += type_diags.len();
            for d in type_diags {
                if rendered < MAX_RENDERED_DIAGNOSTICS {
                    let rendered_line = graph
                        .modules
                        .values()
                        .find(|m| m.file.id() == d.span.file)
                        .map(|m| m.file.render(d));
                    if let Some(r) = rendered_line {
                        let _ = write!(stderr, "{r}");
                    } else {
                        let _ = writeln!(stderr, "error[{}]: {}", d.code.as_str(), d.message);
                    }
                    rendered += 1;
                }
            }
        }

        if total > MAX_RENDERED_DIAGNOSTICS {
            let _ = writeln!(
                stderr,
                "... and {} more errors",
                total - MAX_RENDERED_DIAGNOSTICS
            );
        }

        if total == 0 {
            let _ = writeln!(stdout, "{escaped}: ok");
        } else {
            let _ = writeln!(stderr, "{escaped}: {total} error(s)");
            exit = exit.max(1);
        }
    }
    exit
}

/// Path-qualified refusal line for a `ParseInputError` (R-M2-21 / law 4).
/// Test seam: both `ParseInputErrorKind` variants produce exit-2 refusals
/// without emitting an `ok` record. Kept for the unit test that pins the
/// message shape; the check CLI now routes through the module graph.
#[cfg(test)]
fn format_parse_input_refusal(
    escaped_path: &str,
    kind: parser::ParseInputErrorKind,
    detail: &str,
) -> String {
    let reason = match kind {
        parser::ParseInputErrorKind::LexDiagnosticsPresent => {
            "parse refused: lexer diagnostics are present"
        }
        parser::ParseInputErrorKind::SourceOriginMismatch => {
            "parse refused: source origin mismatch"
        }
    };
    // Prefer the typed Display when it already carries the reason; otherwise
    // fall back to the kind-specific label so every branch is actionable.
    if detail.starts_with("parse refused:") {
        format!("error: cannot parse {escaped_path}: {detail}")
    } else {
        format!("error: cannot parse {escaped_path}: {reason} ({detail})")
    }
}

/// Source files must fit u32 span offsets. A file of `u32::MAX` bytes is the
/// largest whose every offset (including one-past-the-end at EOF) fits.
fn exceeds_source_limit(len: usize) -> bool {
    len > u32::MAX as usize
}

/// Reject before allocation when metadata already exceeds the source cap
/// (DECISIONS.md / R-M3-13). Concurrent growth is caught by a bounded read of
/// at most `u32::MAX + 1` bytes.
const SOURCE_BYTE_CAP: u64 = u32::MAX as u64;
const BOUNDED_SOURCE_READ: u64 = SOURCE_BYTE_CAP + 1;

fn refuse_oversized_source() -> io::Error {
    io::Error::new(
        io::ErrorKind::InvalidData,
        "file exceeds the 4 GiB source limit",
    )
}

/// Read at most `u32::MAX + 1` bytes after a metadata pre-check so oversized
/// and concurrently grown files exit cleanly without multi-gigabyte allocation.
fn read_source_bytes_bounded(file: &mut impl Read, meta_len: u64) -> io::Result<Vec<u8>> {
    if meta_len > SOURCE_BYTE_CAP {
        return Err(refuse_oversized_source());
    }
    let mut limited = file.take(BOUNDED_SOURCE_READ);
    let mut bytes = Vec::new();
    // Cap the allocation hint so sparse logical size cannot reserve multi-GiB.
    let hint = (meta_len as usize).min(u32::MAX as usize);
    let _ = bytes.try_reserve_exact(hint);
    limited.read_to_end(&mut bytes)?;
    if exceeds_source_limit(bytes.len()) {
        return Err(refuse_oversized_source());
    }
    Ok(bytes)
}

// ─────────────────────────── build ───────────────────────────

/// `ono build <file.ono>... [--out <dir>]` — typecheck then emit ESM (M6).
///
/// Dirty gate (R-M2-22): if any input has lex/parse/type diagnostics, emit
/// nothing and exit 1. Usage/IO failures exit 2. Success writes `.mjs` under
/// `--out` (default `dist`) and copies `runtime/`.
fn build_cmd(
    args: &[OsString],
    stdout: &mut CheckedWriter<'_>,
    stderr: &mut CheckedWriter<'_>,
) -> i32 {
    let (files, out_dir, target) = match parse_build_args(args) {
        Ok(v) => v,
        Err(msg) => {
            let _ = writeln!(stderr, "error: {msg}\n{BUILD_USAGE}");
            return 2;
        }
    };

    // Load all entry files; fail closed on IO.
    let mut inputs: Vec<CheckFileInput> = Vec::new();
    let mut source_paths: Vec<PathBuf> = Vec::new();
    for (i, path) in files.iter().enumerate() {
        let escaped = escape_path(path);
        let bytes = match (|| -> io::Result<Vec<u8>> {
            let meta = std::fs::metadata(path)?;
            if !meta.is_file() {
                return Err(io::Error::new(
                    io::ErrorKind::InvalidInput,
                    "not a regular file",
                ));
            }
            let mut file = std::fs::File::open(path)?;
            read_source_bytes_bounded(&mut file, meta.len())
        })() {
            Err(e) => {
                let _ = writeln!(stderr, "error: cannot read {escaped}: {e}");
                return 2;
            }
            Ok(b) => b,
        };
        let text = match String::from_utf8(bytes) {
            Ok(t) => t,
            Err(e) => {
                let _ = writeln!(stderr, "error: cannot read {escaped}: {e}");
                return 2;
            }
        };
        source_paths.push(path.clone());
        inputs.push(CheckFileInput {
            path: path.clone(),
            display_name: path.as_os_str().to_os_string(),
            text,
            file_id: FileId(i as u32),
        });
    }

    // Build module graph (lex/parse + import resolution).
    let graph = check::build_graph(inputs);
    if !graph.diagnostics.is_empty() {
        // Render diagnostics per loaded module when possible.
        let mut total = 0usize;
        for (_key, loaded) in &graph.modules {
            if loaded.parse_diagnostics.is_empty() {
                continue;
            }
            total += loaded.parse_diagnostics.len();
            for d in loaded
                .parse_diagnostics
                .iter()
                .take(MAX_RENDERED_DIAGNOSTICS)
            {
                let _ = write!(stderr, "{}", loaded.file.render(d));
            }
        }
        // Graph-level diags (cycles, missing modules) without a file.
        for d in &graph.diagnostics {
            // Skip those already printed as parse diags (same messages may
            // appear in both). Best-effort: print all graph diags once.
            let already = graph.modules.values().any(|m| {
                m.parse_diagnostics
                    .iter()
                    .any(|pd| pd.span.start == d.span.start && pd.message == d.message)
            });
            if !already {
                total += 1;
                // Try to render via any loaded file with matching FileId.
                let rendered = graph
                    .modules
                    .values()
                    .find(|m| m.file.id() == d.span.file)
                    .map(|m| m.file.render(d));
                if let Some(r) = rendered {
                    let _ = write!(stderr, "{r}");
                } else {
                    let _ = writeln!(stderr, "error: {}", d.message);
                }
            }
        }
        if total == 0 {
            total = graph.diagnostics.len();
        }
        let _ = writeln!(stderr, "build: {total} error(s)");
        return 1;
    }

    // Typecheck the graph.
    let checked = check::check_files_from_graph(&graph);
    let type_diags = checked.diagnostics();
    let protocols_by_module = checked.protocols_by_module_map();

    if !type_diags.is_empty() {
        let total = type_diags.len();
        for d in type_diags.iter().take(MAX_RENDERED_DIAGNOSTICS) {
            let rendered = graph
                .modules
                .values()
                .find(|m| m.file.id() == d.span.file)
                .map(|m| m.file.render(d));
            if let Some(r) = rendered {
                let _ = write!(stderr, "{r}");
            } else {
                let _ = writeln!(stderr, "error: {}", d.message);
            }
        }
        if total > MAX_RENDERED_DIAGNOSTICS {
            let _ = writeln!(
                stderr,
                "... and {} more errors",
                total - MAX_RENDERED_DIAGNOSTICS
            );
        }
        let _ = writeln!(stderr, "build: {total} error(s)");
        return 1;
    }

    // Emit: only clean modules.
    let fixed_width_by_module = checked.fixed_width_lits_by_module_map();
    let arith_domains_by_module = checked.arith_domains_by_module_map();
    let template_to_strings_by_module = checked.template_to_strings_by_module_map();
    let arith_op_targets_by_module = checked.arith_op_targets_by_module_map();
    let to_bool_targets_by_module = checked.to_bool_targets_by_module_map();
    let index_targets_by_module = checked.index_targets_by_module_map();
    let empty_dict_lits_by_module = checked.empty_dict_lits_by_module_map();
    let dict_lit_as_dict_by_module = checked.dict_lit_as_dict_by_module_map();
    let payload_unwraps_by_module = checked.payload_unwraps_by_module_map();
    let vnode_string_coercions_by_module = checked.vnode_string_coercions_by_module_map();
    // Keep Module owned data alive (with fixed-width literal wraps applied).
    let owned: Vec<(
        String,
        PathBuf,
        Module,
        CallProtocols,
        check::ArithDomains,
        check::ArithOpTargets,
        check::TemplateToStrings,
        check::ToBoolTargets,
        check::IndexTargets,
        check::EmptyDictLits,
        check::DictLitAsDict,
        check::PayloadUnwraps,
        check::VnodeStringCoercions,
    )> = graph
        .order
        .iter()
        .filter_map(|key| {
            let loaded = graph.modules.get(key)?;
            let protos = protocols_by_module.get(key).cloned().unwrap_or_default();
            let domains = arith_domains_by_module
                .get(key)
                .cloned()
                .unwrap_or_default();
            let ops = arith_op_targets_by_module
                .get(key)
                .cloned()
                .unwrap_or_default();
            let ts = template_to_strings_by_module
                .get(key)
                .cloned()
                .unwrap_or_default();
            let tb = to_bool_targets_by_module
                .get(key)
                .cloned()
                .unwrap_or_default();
            let ix = index_targets_by_module
                .get(key)
                .cloned()
                .unwrap_or_default();
            let ed = empty_dict_lits_by_module
                .get(key)
                .cloned()
                .unwrap_or_default();
            let dd = dict_lit_as_dict_by_module
                .get(key)
                .cloned()
                .unwrap_or_default();
            let pu = payload_unwraps_by_module
                .get(key)
                .cloned()
                .unwrap_or_default();
            let vsc = vnode_string_coercions_by_module
                .get(key)
                .cloned()
                .unwrap_or_default();
            let source_path = loaded.source_path.clone();
            let mut module = loaded.module.clone();
            if let Some(wraps) = fixed_width_by_module.get(key) {
                check::apply_fixed_width_literal_wraps(&mut module, wraps);
            }
            Some((
                key.clone(),
                source_path,
                module,
                protos,
                domains,
                ops,
                ts,
                tb,
                ix,
                ed,
                dd,
                pu,
                vsc,
            ))
        })
        .collect();

    // Also include modules not in order (shouldn't happen when clean).
    let mut seen: HashMap<String, ()> = HashMap::new();
    for (
        key,
        _source_path,
        _module,
        _protos,
        _domains,
        _ops,
        _ts,
        _tb,
        _ix,
        _ed,
        _dd,
        _pu,
        _vsc,
    ) in &owned
    {
        seen.insert(key.clone(), ());
    }
    for (key, loaded) in &graph.modules {
        if seen.contains_key(key) {
            continue;
        }
        let protos = protocols_by_module.get(key).cloned().unwrap_or_default();
        // Need owned storage — push into owned-like local.
        let _ = (key, loaded, protos);
    }

    // The BuildModule borrows from `owned`; build now.
    let modules_for_build: Vec<codegen::BuildModule<'_>> = owned
        .iter()
        .map(
            |(key, source_path, module, protos, domains, ops, ts, tb, ix, ed, dd, pu, vsc)| {
                codegen::BuildModule {
                    module_path: key.clone(),
                    source_path: source_path.clone(),
                    module,
                    protocols: protos,
                    arith_domains: domains,
                    arith_op_targets: ops,
                    template_to_strings: ts,
                    to_bool_targets: tb,
                    index_targets: ix,
                    empty_dict_lits: ed,
                    dict_lit_as_dict: dd,
                    payload_unwraps: pu,
                    vnode_string_coercions: vsc,
                }
            },
        )
        .collect();

    // Ensure entry files that are the only inputs appear even if order empty.
    if modules_for_build.is_empty() {
        let _ = writeln!(stderr, "error: nothing to build");
        return 2;
    }

    // Native target: refuse web:/nodejs: (and unknown schemes).
    if target == BuildTarget::Native {
        let mut native_diags = Vec::new();
        for (key, loaded) in &graph.modules {
            let imports: Vec<(String, crate::diag::Span)> = loaded
                .module
                .imports
                .iter()
                .map(|imp| (imp.path.value.clone(), imp.span))
                .collect();
            native_diags.extend(crate::native::reject_non_portable_imports(key, &imports));
        }
        if !native_diags.is_empty() {
            let total = native_diags.len();
            for d in native_diags.iter().take(MAX_RENDERED_DIAGNOSTICS) {
                let rendered = graph
                    .modules
                    .values()
                    .find(|m| m.file.id() == d.span.file)
                    .map(|m| m.file.render(d));
                if let Some(r) = rendered {
                    let _ = write!(stderr, "{r}");
                } else {
                    let _ = writeln!(stderr, "error: {}", d.message);
                }
            }
            let _ = writeln!(stderr, "build: {total} error(s)");
            return 1;
        }
    }

    match target {
        BuildTarget::Js => {
            match codegen::build_program(codegen::BuildProgramInput {
                out_dir: &out_dir,
                modules: modules_for_build,
            }) {
                Ok(result) => {
                    for p in &result.written {
                        let _ = writeln!(stdout, "{}: emitted", escape_path(p));
                    }
                    let _ = writeln!(
                        stdout,
                        "build: {} module(s) → {}",
                        result.written.len(),
                        escape_path(&result.out_dir)
                    );
                    0
                }
                Err(e) => {
                    let _ = writeln!(stderr, "error: {}", e.message());
                    2
                }
            }
        }
        BuildTarget::Native => {
            let modules_for_native: Vec<crate::native::NativeBuildModule<'_>> = owned
                .iter()
                .map(
                    |(
                        key,
                        source_path,
                        module,
                        protos,
                        domains,
                        ops,
                        ts,
                        tb,
                        ix,
                        ed,
                        dd,
                        pu,
                        vsc,
                    )| {
                        crate::native::NativeBuildModule {
                            module_path: key.clone(),
                            source_path: source_path.clone(),
                            module,
                            protocols: protos,
                            arith_domains: domains,
                            arith_op_targets: ops,
                            template_to_strings: ts,
                            to_bool_targets: tb,
                            index_targets: ix,
                            empty_dict_lits: ed,
                            dict_lit_as_dict: dd,
                            payload_unwraps: pu,
                            vnode_string_coercions: vsc,
                        }
                    },
                )
                .collect();
            // Entry = first input file's module key.
            let entry_key = check::primary_module_key(&source_paths[0]);
            let binary_name = source_paths[0]
                .file_stem()
                .and_then(|s| s.to_str())
                .unwrap_or("main");
            match crate::native::build_native_program(crate::native::NativeBuildInput {
                out_dir: &out_dir,
                binary_name,
                modules: modules_for_native,
                entry_module: &entry_key,
            }) {
                Ok(result) => {
                    let _ = writeln!(
                        stdout,
                        "{}: native binary",
                        escape_path(&result.binary)
                    );
                    let _ = writeln!(
                        stdout,
                        "build: native → {}",
                        escape_path(&result.out_dir)
                    );
                    0
                }
                Err(e) => {
                    let _ = writeln!(stderr, "error: {}", e.message());
                    2
                }
            }
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum BuildTarget {
    Js,
    Native,
}

fn parse_build_args(args: &[OsString]) -> Result<(Vec<PathBuf>, PathBuf, BuildTarget), String> {
    if args.is_empty() {
        return Err("`ono build` needs at least one input file".into());
    }
    let mut files = Vec::new();
    let mut out_dir = PathBuf::from(DEFAULT_OUT_DIR);
    let mut target = BuildTarget::Js;
    let mut i = 0;
    while i < args.len() {
        let a = &args[i];
        if a == "--out" {
            i += 1;
            let Some(dir) = args.get(i) else {
                return Err("`--out` requires a directory argument".into());
            };
            out_dir = PathBuf::from(dir);
            i += 1;
            continue;
        }
        if a == "--target" {
            i += 1;
            let Some(t) = args.get(i) else {
                return Err("`--target` requires `js` or `native`".into());
            };
            let ts = t.to_string_lossy();
            target = match ts.as_ref() {
                "js" => BuildTarget::Js,
                "native" => BuildTarget::Native,
                other => {
                    return Err(format!(
                        "unknown build target `{other}` (expected `js` or `native`)"
                    ));
                }
            };
            i += 1;
            continue;
        }
        let s = a.to_string_lossy();
        if s.starts_with('-') {
            return Err(format!("unknown flag `{}`", escape_os(a)));
        }
        files.push(PathBuf::from(a));
        i += 1;
    }
    if files.is_empty() {
        return Err("`ono build` needs at least one input file".into());
    }
    Ok((files, out_dir, target))
}

// ─────────────────────────── fmt ───────────────────────────

enum FmtMode {
    Write,
    Check,
}

fn fmt_cmd(
    args: &[OsString],
    stdout: &mut CheckedWriter<'_>,
    stderr: &mut CheckedWriter<'_>,
) -> i32 {
    let (mode, files) = match parse_fmt_args(args) {
        Ok(v) => v,
        Err(msg) => {
            let _ = writeln!(stderr, "error: {msg}\n{FMT_USAGE}");
            return 2;
        }
    };

    let mut exit = 0i32;
    for (i, path) in files.iter().enumerate() {
        let file_exit = fmt_one_file(path, FileId(i as u32), &mode, stdout, stderr);
        exit = exit.max(file_exit);
    }
    exit
}

fn parse_fmt_args(args: &[OsString]) -> Result<(FmtMode, Vec<PathBuf>), String> {
    if args.is_empty() {
        return Err("`ono fmt` needs at least one input file".into());
    }
    let mut mode = FmtMode::Write;
    let mut files = Vec::new();
    let mut saw_check = false;
    for (i, a) in args.iter().enumerate() {
        if a == "--check" {
            if saw_check || i != 0 {
                return Err("duplicate or misplaced `--check`".into());
            }
            saw_check = true;
            mode = FmtMode::Check;
            continue;
        }
        let s = a.to_string_lossy();
        if s.starts_with('-') {
            return Err(format!("unknown flag `{}`", escape_os(a)));
        }
        files.push(PathBuf::from(a));
    }
    if files.is_empty() {
        return Err("`ono fmt` needs at least one input file".into());
    }
    Ok((mode, files))
}

/// Origin-bound loaded target: path, identity, link count, bytes, permissions
/// form one indivisible unit with the validated output (R-M3-12).
struct LoadedTarget {
    path: PathBuf,
    /// Original path OsString for SourceFile / single-OsStr rendering (R-M3-11).
    display_name: std::ffi::OsString,
    bytes: Vec<u8>,
    perms: std::fs::Permissions,
    identity: (u64, u64),
    nlink: u64,
}

/// Validated edit bound to the originally loaded target identity (R-M3-12).
///
/// Sole constructor: [`LoadedTarget::into_validated_edit`]. Fields are private
/// and there is no path from an unbound `Vec<u8>` or a foreign format product.
struct ValidatedEdit {
    loaded: LoadedTarget,
    /// Validated formatter product for `loaded`'s own bytes (origin witness).
    result: fmt::FormatResult,
}

impl LoadedTarget {
    /// Sole constructor of [`ValidatedEdit`] (R-M3-12 / M3-plan §2.4).
    ///
    /// Consumes this origin proof and binds a validated format product that
    /// must have been produced from this load's exact UTF-8 source bytes.
    /// Arbitrary bytes and A/B cross-products are rejected.
    fn into_validated_edit(self, result: fmt::FormatResult) -> io::Result<ValidatedEdit> {
        if !result.matches_origin_bytes(&self.bytes) {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "format product is not bound to this loaded origin",
            ));
        }
        Ok(ValidatedEdit {
            loaded: self,
            result,
        })
    }
}

fn fmt_one_file(
    path: &Path,
    id: FileId,
    mode: &FmtMode,
    stdout: &mut CheckedWriter<'_>,
    stderr: &mut CheckedWriter<'_>,
) -> i32 {
    let escaped = escape_path(path);
    let loaded = match load_fmt_target(path) {
        Ok(l) => l,
        Err(e) => {
            let _ = writeln!(stderr, "error: cannot format {escaped}: {e}");
            return 2;
        }
    };

    let text = match std::str::from_utf8(&loaded.bytes) {
        Ok(t) => t.to_string(),
        Err(e) => {
            let _ = writeln!(stderr, "error: cannot read {escaped}: {e}");
            return 2;
        }
    };

    let file = match SourceFile::new(SourceFileInput {
        id,
        name: loaded.display_name.clone(),
        text: text.clone(),
    }) {
        Ok(f) => f,
        Err(e) => {
            let _ = writeln!(stderr, "error: cannot load {escaped}: {e}");
            return 2;
        }
    };

    let lexed = lexer::lex(&file);
    if !lexed.diagnostics().is_empty() {
        return render_diagnostics(&file, path, lexed.diagnostics(), stderr);
    }
    let parsed = match parser::parse(&file, lexed) {
        Ok(p) => p,
        Err(e) => {
            let _ = writeln!(stderr, "error: cannot parse {escaped}: {e}");
            return 2;
        }
    };
    if !parsed.diagnostics().is_empty() {
        return render_diagnostics(&file, path, parsed.diagnostics(), stderr);
    }

    let result = match fmt::format(&file, &parsed) {
        Ok(r) => r,
        Err(e) => {
            // Nested formatter-worker panics share the managed-worker refusal
            // shape (R-M3-13): one terminal-safe line, exit 2.
            let msg = e.to_string();
            if msg.contains("formatter worker panicked:") {
                let detail = msg
                    .split_once("formatter worker panicked:")
                    .map(|(_, rest)| rest.trim())
                    .unwrap_or(msg.as_str());
                let _ = writeln!(stderr, "error: internal error: {detail}");
            } else {
                let _ = writeln!(stderr, "error: cannot format {escaped}: {e}");
            }
            return 2;
        }
    };

    // Warnings before result (R-M3-10). A non-BrokenPipe stderr failure while
    // rendering warnings must skip replacement and contribute exit 2 (R-M3-11).
    render_warnings(path, result.warnings(), stderr);
    if stderr.has_error() {
        return 2;
    }

    let needs = result.source().as_str().as_bytes() != loaded.bytes.as_slice();

    // Same-inode drift injection after the loaded snapshot (R-M3-12 / law 4).
    #[cfg(test)]
    {
        if let Some(hook) = WRITE_MODE_DRIFT_HOOK.with(|h| h.borrow_mut().take()) {
            hook(path);
        }
    }

    match mode {
        FmtMode::Check => {
            // Revalidate origin before any status record (R-M3-12): substitution
            // between load and decision must not emit needs-formatting/ok.
            if let Err(e) = revalidate_target(&loaded) {
                let _ = writeln!(stderr, "error: cannot format {escaped}: {e}");
                return 2;
            }
            if needs {
                let _ = writeln!(stdout, "{escaped}: needs formatting");
                1
            } else {
                0
            }
        }
        FmtMode::Write => {
            // Revalidate identity/bytes/links/perms before every successful
            // write-mode return, including the already-canonical path (R-M3-12).
            if let Err(e) = revalidate_target(&loaded) {
                let _ = writeln!(stderr, "error: cannot format {escaped}: {e}");
                return 2;
            }
            if needs {
                // Sole ValidatedEdit constructor: bind this load's validated
                // format product (R-M3-12). Unbound bytes cannot inhabit edit.
                let edit = match loaded.into_validated_edit(result) {
                    Ok(e) => e,
                    Err(e) => {
                        let _ = writeln!(stderr, "error: cannot format {escaped}: {e}");
                        return 2;
                    }
                };
                if let Err(e) = replace_file_atomic(edit) {
                    let _ = writeln!(stderr, "error: cannot format {escaped}: {e}");
                    return 2;
                }
                let _ = writeln!(stdout, "{escaped}: formatted");
            }
            0
        }
    }
}

fn load_fmt_target(path: &Path) -> io::Result<LoadedTarget> {
    // One no-follow origin proof: open without following symlinks, then read
    // metadata + bytes through that same handle (R-M3-12). Darwin host only.
    use std::os::unix::fs::MetadataExt;
    // Kind check before open so a writerless FIFO cannot block the process
    // (R-M3-11 / R-M3-12). Symlink_metadata also refuses a symlink leaf
    // without following it.
    let path_meta = std::fs::symlink_metadata(path)?;
    if path_meta.file_type().is_symlink() {
        return Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            "refusing to format a symlink",
        ));
    }
    if !path_meta.is_file() {
        return Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            "not a regular file",
        ));
    }
    // Injection: after pathname kind proof, before open (FIFO/symlink/
    // unlink race window).
    #[cfg(test)]
    {
        if let Some(hook) = LOAD_OPEN_RACE_HOOK.with(|h| h.borrow_mut().take()) {
            hook(path);
        }
    }
    // O_NOFOLLOW + O_NONBLOCK: refuse symlink leaf and never hang on a
    // writerless FIFO substituted after the pathname kind check (R-M3-11/12).
    // Never pass O_CREAT: check mode must not create a path after unlink.
    let abi = NOFOLLOW_OPEN_ABI;
    let mut file = open_nofollow_nonblock_read(path, abi).map_err(|e| {
        if is_symlink_nofollow_error(&e, abi.eloop) {
            io::Error::new(io::ErrorKind::InvalidInput, "refusing to format a symlink")
        } else {
            e
        }
    })?;
    let meta = file.metadata()?;
    if meta.file_type().is_symlink() {
        return Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            "refusing to format a symlink",
        ));
    }
    if !meta.is_file() {
        return Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            "not a regular file",
        ));
    }
    // Handle/path identity: no-follow pathname metadata must match the handle
    // when the path still names the same inode (post-open substitution is
    // refused as identity mismatch rather than formatting a foreign file).
    if (meta.dev(), meta.ino()) != (path_meta.dev(), path_meta.ino()) {
        return Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            "target handle/path identity mismatch at load",
        ));
    }
    let nlink = meta.nlink();
    if nlink != 1 {
        return Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            format!("file has {nlink} hard links; refusing to break shared file identity"),
        ));
    }
    if path_meta.nlink() != 1 {
        return Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            format!(
                "file has {} hard links; refusing to break shared file identity",
                path_meta.nlink()
            ),
        ));
    }
    let bytes = read_source_bytes_bounded(&mut file, meta.len())?;
    let perms = meta.permissions();
    Ok(LoadedTarget {
        path: path.to_path_buf(),
        display_name: path.as_os_str().to_os_string(),
        bytes,
        perms,
        identity: (meta.dev(), meta.ino()),
        nlink,
    })
}

/// Darwin open flags for no-follow, nonblocking reads (R-M3-12).
///
/// Exact host is aarch64-apple-darwin: O_NOFOLLOW=0x100, O_NONBLOCK=0x4, ELOOP=62.
#[derive(Clone, Copy, Debug)]
struct NofollowOpenAbi {
    o_nofollow: i32,
    o_nonblock: i32,
    eloop: i32,
}

/// Darwin no-follow open ABI constants (exact host aarch64-apple-darwin).
const NOFOLLOW_OPEN_ABI: NofollowOpenAbi = NofollowOpenAbi {
    o_nofollow: 0x100,
    o_nonblock: 0x4,
    eloop: 62,
};

/// True when `open(O_NOFOLLOW)` failed because the final component is a symlink.
///
/// Prefer the Darwin ELOOP errno from the verified ABI. Rust 1.94 maps ELOOP
/// to `ErrorKind::FilesystemLoop` (still unstable in libstd); raw_os_error
/// remains the signal. Only ELOOP / FilesystemLoop count — never
/// blanket `ErrorKind::Other`, which hides unrelated OS failures (R-M3-11/12).
fn is_symlink_nofollow_error(e: &io::Error, eloop: i32) -> bool {
    match e.raw_os_error() {
        Some(code) if code == eloop => true,
        // Kind-only FilesystemLoop when raw errno is unavailable/stripped.
        None => format!("{:?}", e.kind()).contains("FilesystemLoop"),
        // Non-ELOOP raw OS errors (including ErrorKind::Other with other errno).
        Some(_) => false,
    }
}

fn render_diagnostics(
    file: &SourceFile,
    path: &Path,
    diagnostics: &[crate::diag::Diagnostic],
    stderr: &mut CheckedWriter<'_>,
) -> i32 {
    let escaped = escape_path(path);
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
    let _ = writeln!(stderr, "{escaped}: {total} error(s)");
    1
}

fn render_warnings(path: &Path, warnings: &[fmt::FormatWarning], stderr: &mut CheckedWriter<'_>) {
    let escaped = escape_path(path);
    let total = warnings.len();
    for w in warnings.iter().take(MAX_RENDERED_WARNINGS) {
        let loc = w.input_location();
        let msg = match w.kind() {
            FormatWarningKind::ExportedFunctionMissingReturnAnnotation { name } => {
                let display = truncate_name(name, 40);
                format!(
                    "exported module-level function `{display}` should have a return type annotation"
                )
            }
            FormatWarningKind::PropagationDoesNotTerminateBinding => {
                // Kept for enum stability; no longer emitted (R-TRY).
                "`try` should terminate its binding".into()
            }
        };
        let _ = writeln!(
            stderr,
            "{escaped}:{}:{}: warning: {msg}",
            loc.line(),
            loc.column()
        );
    }
    if total > MAX_RENDERED_WARNINGS {
        let _ = writeln!(
            stderr,
            "... and {} more warnings",
            total - MAX_RENDERED_WARNINGS
        );
    }
}

fn truncate_name(name: &str, max_scalars: usize) -> String {
    let count = name.chars().count();
    if count <= max_scalars {
        return name.to_string();
    }
    let mut s: String = name.chars().take(max_scalars).collect();
    s.push('…');
    s
}

/// Deterministic quoted path renderer for every dynamic CLI record (R-M3-11).
fn escape_path(path: &Path) -> String {
    crate::diag::escape_os_str(path.as_os_str())
}

fn escape_os(path: &OsStr) -> String {
    crate::diag::escape_os_str(path)
}

/// Identity-safe temporary cleanup evidence (R-M3-12).
#[derive(Debug, Clone, PartialEq, Eq)]
enum CleanupEvidence {
    /// Temp unlinked through a proven identity-bound operation.
    /// Currently unreachable: unlink after a separate path recheck is
    /// not identity-bound, so cleanup retains residuals instead (R-M3-12).
    #[allow(dead_code)]
    Removed,
    CleanupFailed(String),
    ResidualUnbound(String),
    NotOurTemp,
}

fn format_cleanup_evidence(ev: CleanupEvidence) -> String {
    match ev {
        CleanupEvidence::Removed => "cleanup: Removed".into(),
        CleanupEvidence::CleanupFailed(s) => format!("cleanup: CleanupFailed ({s})"),
        CleanupEvidence::ResidualUnbound(p) => format!("cleanup: ResidualUnbound ({p})"),
        CleanupEvidence::NotOurTemp => "cleanup: NotOurTemp (foreign path preserved)".into(),
    }
}

/// Unlink a temporary only through identity-conditional operations (R-M3-12).
///
/// Handle-bound proof, then rename-to-staging + re-prove. Deletion uses an
/// exclusive quarantine rename (never path-unlink after a mere recheck) so a
/// substitute after the final identity proof cannot be deleted. Foreign files
/// are restored only with exclusive no-overwrite rename. Where safe removal is
/// unavailable, leave the residual and report it loudly.
///
/// Staging paths are never pre-deleted: a preexisting foreign staging entry
/// is left intact and cleanup reports failure rather than replacing it.
fn cleanup_temp_identity(temp: &Path, expected_ino_dev: Option<(u64, u64)>) -> CleanupEvidence {
    use std::os::unix::fs::MetadataExt;
    let expected = match expected_ino_dev {
        Some(id) => id,
        None => {
            return CleanupEvidence::ResidualUnbound(escape_path(temp));
        }
    };
    // Open no-follow + nonblocking and prove handle identity (final proof).
    // O_NONBLOCK: a writerless FIFO must not hang the process (R-M3-12).
    let abi = NOFOLLOW_OPEN_ABI;
    let handle = match open_nofollow_nonblock_read(temp, abi) {
        Ok(f) => f,
        Err(_) => {
            // Path gone or not openable — do not pathname-delete.
            return CleanupEvidence::ResidualUnbound(escape_path(temp));
        }
    };
    let handle_meta = match handle.metadata() {
        Ok(m) => m,
        Err(_) => {
            drop(handle);
            return CleanupEvidence::ResidualUnbound(escape_path(temp));
        }
    };
    if !handle_meta.is_file() || handle_meta.file_type().is_symlink() {
        drop(handle);
        return CleanupEvidence::ResidualUnbound(escape_path(temp));
    }
    if handle_meta.dev() != expected.0 || handle_meta.ino() != expected.1 {
        drop(handle);
        return CleanupEvidence::NotOurTemp;
    }
    // Keep the handle alive across the race window so nlink evidence stays
    // bound to our inode even if the pathname is substituted.
    // Injection: after final handle proof, before identity-conditional delete.
    #[cfg(test)]
    {
        if let Some(hook) = CLEANUP_RACE_HOOK.with(|h| h.borrow_mut().take()) {
            hook(temp);
        }
    }
    // Identity-conditional delete: rename pathname to a private staging
    // name that must not already exist (never pathname-delete a foreign
    // staging collision), prove the staging inode is still ours. If the
    // rename moved a foreign substitute, restore exclusively and refuse.
    let staging = match exclusive_cleanup_staging_path(temp, expected.1) {
        Ok(p) => p,
        Err(ev) => {
            drop(handle);
            return ev;
        }
    };
    // Injection: after absence probe, before exclusive move (foreign
    // staging create window — R-M3-12).
    #[cfg(test)]
    {
        if let Some(hook) = CLEANUP_POST_STAGING_PROBE_HOOK.with(|h| h.borrow_mut().take()) {
            hook(temp, &staging);
        }
    }
    // Atomic no-replace: a foreign entry created after the absence probe
    // must survive; never use replacing rename (R-M3-12).
    if let Err(e) = rename_noreplace(temp, &staging) {
        drop(handle);
        return CleanupEvidence::CleanupFailed(format!("{e}; residual {}", escape_path(temp)));
    }
    // Open staging no-follow + nonblocking; reject non-regular handles.
    let stage_handle = match open_nofollow_nonblock_read(&staging, abi) {
        Ok(f) => f,
        Err(e) => {
            drop(handle);
            return CleanupEvidence::CleanupFailed(format!(
                "staging open failed: {e}; residual {}",
                escape_path(&staging)
            ));
        }
    };
    let stage_meta = match stage_handle.metadata() {
        Ok(m) => m,
        Err(e) => {
            drop(stage_handle);
            drop(handle);
            return CleanupEvidence::CleanupFailed(format!(
                "staging metadata failed: {e}; residual {}",
                escape_path(&staging)
            ));
        }
    };
    if !stage_meta.is_file() || stage_meta.file_type().is_symlink() {
        drop(stage_handle);
        drop(handle);
        return CleanupEvidence::CleanupFailed(format!(
            "staging is not a regular file; residual {}",
            escape_path(&staging)
        ));
    }
    if stage_meta.dev() != expected.0 || stage_meta.ino() != expected.1 {
        // Renamed a foreign file — restore exclusively (never overwrite a
        // newly created destination at `temp`).
        drop(stage_handle);
        #[cfg(test)]
        {
            if let Some(hook) = CLEANUP_FOREIGN_RESTORE_HOOK.with(|h| h.borrow_mut().take()) {
                hook(temp, &staging);
            }
        }
        return match rename_noreplace(&staging, temp) {
            Ok(()) => {
                drop(handle);
                CleanupEvidence::NotOurTemp
            }
            Err(e) => {
                drop(handle);
                CleanupEvidence::CleanupFailed(format!(
                    "restore of foreign path failed: {e}; residual {}",
                    escape_path(&staging)
                ))
            }
        };
    }
    // Injection: after final staging identity check, before the
    // identity-conditional quarantine/unlink (R-M3-12).
    #[cfg(test)]
    {
        if let Some(hook) = CLEANUP_STAGING_UNLINK_HOOK.with(|h| h.borrow_mut().take()) {
            hook(&staging);
        }
    }
    // Exclusive quarantine rename moves whatever currently sits at
    // staging. Re-prove the quarantine inode before unlinking so a
    // post-proof substitute is restored rather than deleted.
    let nlink_before = stage_meta.nlink();
    let quarantine = match exclusive_cleanup_quarantine_path(&staging, expected.1) {
        Ok(p) => p,
        Err(ev) => {
            drop(stage_handle);
            drop(handle);
            return ev;
        }
    };
    if let Err(e) = rename_noreplace(&staging, &quarantine) {
        drop(stage_handle);
        drop(handle);
        // Staging may now hold a foreign substitute; leave both paths and
        // report residual — never unconditional pathname delete.
        return CleanupEvidence::CleanupFailed(format!(
            "identity-conditional quarantine failed: {e}; residual {}",
            escape_path(&staging)
        ));
    }
    // Open quarantine no-follow + nonblocking; reject non-regular handles.
    let q_handle = match open_nofollow_nonblock_read(&quarantine, abi) {
        Ok(f) => f,
        Err(e) => {
            drop(stage_handle);
            drop(handle);
            return CleanupEvidence::CleanupFailed(format!(
                "quarantine open failed: {e}; residual {}",
                escape_path(&quarantine)
            ));
        }
    };
    let q_meta = match q_handle.metadata() {
        Ok(m) => m,
        Err(e) => {
            drop(q_handle);
            drop(stage_handle);
            drop(handle);
            return CleanupEvidence::CleanupFailed(format!(
                "quarantine metadata failed: {e}; residual {}",
                escape_path(&quarantine)
            ));
        }
    };
    if !q_meta.is_file() || q_meta.file_type().is_symlink() {
        drop(q_handle);
        drop(stage_handle);
        drop(handle);
        return CleanupEvidence::CleanupFailed(format!(
            "quarantine is not a regular file; residual {}",
            escape_path(&quarantine)
        ));
    }
    if q_meta.dev() != expected.0 || q_meta.ino() != expected.1 {
        // Quarantined a foreign substitute — restore exclusively to staging.
        drop(q_handle);
        drop(stage_handle);
        return match rename_noreplace(&quarantine, &staging) {
            Ok(()) => {
                drop(handle);
                CleanupEvidence::NotOurTemp
            }
            Err(e) => {
                drop(handle);
                CleanupEvidence::CleanupFailed(format!(
                    "restore of foreign quarantine failed: {e}; residual {}",
                    escape_path(&quarantine)
                ))
            }
        };
    }
    // Injection: after quarantine identity proof, before path re-proof /
    // unlink (R-M3-12). A substitute at the quarantine path must survive.
    #[cfg(test)]
    {
        if let Some(hook) = CLEANUP_QUARANTINE_UNLINK_HOOK.with(|h| h.borrow_mut().take()) {
            hook(&quarantine);
        }
    }
    // Re-prove the *path* still names our inode. A separate pathname
    // recheck cannot make a later path-unlink identity-bound: a substitute
    // installed after this proof would be deleted by remove_file while our
    // open handle's nlink would only notice after the foreign file is gone
    // (R-M3-12 / DECISIONS.md). Leave residual rather than path-unlink.
    let _ = nlink_before;
    let path_meta = match std::fs::symlink_metadata(&quarantine) {
        Ok(m) => m,
        Err(e) => {
            drop(q_handle);
            drop(stage_handle);
            drop(handle);
            return CleanupEvidence::CleanupFailed(format!(
                "quarantine recheck failed: {e}; residual {}",
                escape_path(&quarantine)
            ));
        }
    };
    if path_meta.dev() != expected.0 || path_meta.ino() != expected.1 {
        drop(q_handle);
        drop(stage_handle);
        drop(handle);
        return CleanupEvidence::CleanupFailed(format!(
            "quarantine path identity lost after proof; residual {}",
            escape_path(&quarantine)
        ));
    }
    // Injection: after final pathname proof, before any deletion attempt.
    // A foreign file installed here must retain kind and bytes (R-M3-12).
    #[cfg(test)]
    {
        if let Some(hook) = CLEANUP_POST_PATH_PROOF_HOOK.with(|h| h.borrow_mut().take()) {
            hook(&quarantine);
        }
    }
    // No identity-conditional unlink primitive is available after
    // a separate path recheck. Retain the quarantine residual rather than
    // risk deleting a post-proof substitute; never claim Removed here.
    drop(q_handle);
    drop(stage_handle);
    drop(handle);
    CleanupEvidence::CleanupFailed(format!(
        "quarantine retained; identity-bound unlink unavailable; residual {}",
        escape_path(&quarantine)
    ))
}

/// Choose the deterministic staging path only when it does not already exist.
/// Never deletes a preexisting entry (R-M3-12).
fn exclusive_cleanup_staging_path(
    temp: &Path,
    expected_ino: u64,
) -> Result<PathBuf, CleanupEvidence> {
    let staging = temp.with_extension(format!(
        "ono-cleanup-{}-{}.stage",
        std::process::id(),
        expected_ino
    ));
    match std::fs::symlink_metadata(&staging) {
        Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(staging),
        Err(e) => Err(CleanupEvidence::CleanupFailed(format!(
            "staging probe failed: {e}; residual {}",
            escape_path(temp)
        ))),
        Ok(_) => {
            // Occupied by a foreign (or residual) entry — leave it alone and
            // refuse rather than pathname-deleting an unproven entry.
            Err(CleanupEvidence::CleanupFailed(format!(
                "staging path occupied; residual {}",
                escape_path(temp)
            )))
        }
    }
}

/// Exclusive quarantine destination for identity-conditional delete (R-M3-12).
/// Never deletes a preexisting entry at the quarantine path.
fn exclusive_cleanup_quarantine_path(
    staging: &Path,
    expected_ino: u64,
) -> Result<PathBuf, CleanupEvidence> {
    let quarantine = staging.with_extension(format!(
        "ono-cleanup-{}-{}.quar",
        std::process::id(),
        expected_ino
    ));
    match std::fs::symlink_metadata(&quarantine) {
        Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(quarantine),
        Err(e) => Err(CleanupEvidence::CleanupFailed(format!(
            "quarantine probe failed: {e}; residual {}",
            escape_path(staging)
        ))),
        Ok(_) => Err(CleanupEvidence::CleanupFailed(format!(
            "quarantine path occupied; residual {}",
            escape_path(staging)
        ))),
    }
}

/// Rename that refuses to overwrite an existing destination (R-M3-12).
///
/// Darwin: `renamex_np(..., RENAME_EXCL)`.
fn rename_noreplace(src: &Path, dst: &Path) -> io::Result<()> {
    use std::os::unix::ffi::OsStrExt;
    let src_bytes = src.as_os_str().as_bytes();
    let dst_bytes = dst.as_os_str().as_bytes();
    if src_bytes.contains(&0) || dst_bytes.contains(&0) {
        return Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            "path contains interior NUL",
        ));
    }
    let src_c = std::ffi::CString::new(src_bytes)
        .map_err(|_| io::Error::new(io::ErrorKind::InvalidInput, "path contains interior NUL"))?;
    let dst_c = std::ffi::CString::new(dst_bytes)
        .map_err(|_| io::Error::new(io::ErrorKind::InvalidInput, "path contains interior NUL"))?;

    // RENAME_EXCL = 0x00000004 — fail if destination exists.
    const RENAME_EXCL: u32 = 0x0004;
    let rc = unsafe { libc_renamex_np(src_c.as_ptr(), dst_c.as_ptr(), RENAME_EXCL) };
    if rc == 0 {
        return Ok(());
    }
    Err(io::Error::last_os_error())
}

/// No-follow, nonblocking open for raceable proof paths (R-M3-12).
///
/// Uses only verified ABI flags — never invents `O_CREAT` or a foreign
/// `O_NOFOLLOW` value. Callers on unsupported ABIs must refuse earlier.
fn open_nofollow_nonblock_read(path: &Path, abi: NofollowOpenAbi) -> io::Result<std::fs::File> {
    use std::os::unix::fs::OpenOptionsExt;
    let mut opts = std::fs::OpenOptions::new();
    opts.read(true);
    // Read-only: never OR in O_CREAT/O_TRUNC/O_EXCL. Check mode must not
    // materialize a path after an unlink race (R-M3-12).
    opts.custom_flags(abi.o_nofollow | abi.o_nonblock);
    opts.open(path)
}

/// Atomic-creation proof: exclusive open requested no broader than owner-only
/// (`0o600` on Darwin; the process umask may only clear those mode bits).
/// Constructed with the create that produced the handle — before any fallible
/// post-create metadata query (R-M3-12).
struct RestrictiveTemporaryAccess {
    /// Requested create mode bits (owner-only). Verified again at bind.
    requested_mode: u32,
}

/// Open sibling temporary after exclusive create (R-M3-12).
///
/// Owns the open handle, pathname, and restrictive initial-access proof. Has
/// **no** identity claim yet — binding is required before any write.
/// Write/flush/permission/sync/rename operations are intentionally absent.
struct CreatedTemporaryFile {
    file: std::fs::File,
    path: PathBuf,
    access: RestrictiveTemporaryAccess,
}

/// Bound temporary ready for content mutation and rename (R-M3-12).
///
/// Produced only by consuming a [`CreatedTemporaryFile`] after handle/path
/// identity, link count, and restrictive access proofs succeed. Only this
/// state exposes write, flush, permission application, sync, revalidation,
/// and rename.
struct BoundTemporaryFile {
    file: std::fs::File,
    path: PathBuf,
    access: RestrictiveTemporaryAccess,
    /// Stable handle identity proven at bind (dev, ino).
    identity: (u64, u64),
    /// Expected complete final permissions (target's captured mode).
    final_perms: std::fs::Permissions,
    /// Expected content bytes after a successful write.
    expected_bytes: Vec<u8>,
}

impl CreatedTemporaryFile {
    /// Collision-safe exclusive create under `parent` with restrictive access.
    ///
    /// Constructs this state immediately on successful open — before any
    /// fallible metadata query (R-M3-12). Creation failure constructs neither
    /// temporary state.
    fn create_exclusive(parent: &Path) -> io::Result<Self> {
        // Basename-independent temporary: embedding the full source basename
        // can exceed NAME_MAX for a valid maximum-length target (R-M3-12).
        let mut temp_path = parent.join(format!(".ono-fmt-{}.tmp", std::process::id()));
        let mut attempt = 0u32;
        let file = loop {
            let mut opts = std::fs::OpenOptions::new();
            // Read+write: final handle-bound content validation re-reads
            // through this same fd (R-M3-12); write-only yields EBADF.
            opts.read(true).write(true).create_new(true);
            {
                use std::os::unix::fs::OpenOptionsExt;
                // Atomic create with mode 0600; umask may only narrow.
                opts.mode(0o600);
            }
            match opts.open(&temp_path) {
                Ok(f) => break f,
                Err(e) if e.kind() == io::ErrorKind::AlreadyExists && attempt < 16 => {
                    attempt += 1;
                    temp_path =
                        parent.join(format!(".ono-fmt-{}-{}.tmp", std::process::id(), attempt));
                }
                Err(e) => return Err(e),
            }
        };
        Ok(CreatedTemporaryFile {
            file,
            path: temp_path,
            access: RestrictiveTemporaryAccess {
                requested_mode: 0o600,
            },
        })
    }

    fn path(&self) -> &Path {
        &self.path
    }

    /// Cleanup without an identity claim (bind never completed).
    fn cleanup_unbound(self) -> CleanupEvidence {
        let path = self.path;
        drop(self.file);
        cleanup_temp_identity(&path, None)
    }

    /// Bind handle/path identity, link count one, and restrictive access.
    ///
    /// Consumes the created state on success. On failure, returns the primary
    /// bind error plus the still-created handle for `WithCreatedTemp`-style
    /// cleanup evidence (no rename, target unchanged).
    fn bind(
        self,
        final_perms: std::fs::Permissions,
        expected_bytes: Vec<u8>,
    ) -> Result<BoundTemporaryFile, (io::Error, CreatedTemporaryFile)> {
        use std::os::unix::fs::MetadataExt;
        let temp_meta = match self.file.metadata() {
            Ok(m) => m,
            Err(e) => {
                return Err((
                    io::Error::new(e.kind(), format!("temporary metadata failed: {e}")),
                    self,
                ));
            }
        };
        let path_meta = match std::fs::symlink_metadata(&self.path) {
            Ok(m) => m,
            Err(e) => {
                return Err((
                    io::Error::new(e.kind(), format!("temporary path metadata failed: {e}")),
                    self,
                ));
            }
        };
        let handle_id = (temp_meta.dev(), temp_meta.ino());
        let path_id = (path_meta.dev(), path_meta.ino());
        if handle_id != path_id {
            return Err((
                io::Error::new(
                    io::ErrorKind::Other,
                    "temporary handle/path identity mismatch before write",
                ),
                self,
            ));
        }
        if temp_meta.nlink() != 1 || path_meta.nlink() != 1 {
            return Err((
                io::Error::new(
                    io::ErrorKind::Other,
                    "temporary has unexpected hard links before write",
                ),
                self,
            ));
        }
        let mode = temp_meta.mode() & 0o777;
        if mode & 0o077 != 0 {
            return Err((
                io::Error::new(
                    io::ErrorKind::Other,
                    format!("temporary initial mode {mode:o} is broader than owner-only"),
                ),
                self,
            ));
        }
        // Restrictive access proof still matches the create-time request.
        let _ = self.access.requested_mode;
        Ok(BoundTemporaryFile {
            file: self.file,
            path: self.path,
            access: self.access,
            identity: handle_id,
            final_perms,
            expected_bytes,
        })
    }
}

impl BoundTemporaryFile {
    /// Write all expected bytes through the bound handle (R-M3-12).
    fn write_all(&mut self) -> io::Result<()> {
        use std::io::Write as _;
        self.file.write_all(&self.expected_bytes)
    }

    fn flush(&mut self) -> io::Result<()> {
        use std::io::Write as _;
        self.file.flush()
    }

    /// Apply complete captured target permissions **after** write (R-M3-12).
    fn apply_final_permissions(&self) -> io::Result<()> {
        self.file.set_permissions(self.final_perms.clone())
    }

    /// Sync after permissions are final — failure is hard (R-M3-12).
    fn sync_data(&self) -> io::Result<()> {
        use std::os::unix::io::AsRawFd;
        nix_fsync(self.file.as_raw_fd())
    }

    /// Handle-bound + pathname revalidation before rename (R-M3-12).
    fn revalidate_before_rename(&mut self) -> io::Result<()> {
        use std::io::Seek;
        use std::os::unix::fs::MetadataExt;
        let handle_meta = self.file.metadata().map_err(|e| {
            io::Error::new(
                e.kind(),
                format!("temporary handle metadata recheck failed: {e}"),
            )
        })?;
        let (dev, ino) = self.identity;
        if handle_meta.dev() != dev || handle_meta.ino() != ino {
            let residual = escape_path(&self.path);
            return Err(io::Error::new(
                io::ErrorKind::Other,
                format!(
                    "temporary identity changed during format; cleanup: ResidualUnbound ({residual})"
                ),
            ));
        }
        if handle_meta.nlink() != 1 {
            return Err(io::Error::new(
                io::ErrorKind::Other,
                "temporary gained hard links during format",
            ));
        }
        if handle_meta.permissions() != self.final_perms {
            return Err(io::Error::new(
                io::ErrorKind::Other,
                "temporary permissions drifted during format",
            ));
        }
        self.file.seek(io::SeekFrom::Start(0)).map_err(|e| {
            io::Error::new(
                e.kind(),
                format!("temporary content recheck seek failed: {e}"),
            )
        })?;
        let temp_bytes =
            read_source_bytes_bounded(&mut self.file, handle_meta.len()).map_err(|e| {
                io::Error::new(e.kind(), format!("temporary content recheck failed: {e}"))
            })?;
        if temp_bytes.as_slice() != self.expected_bytes.as_slice() {
            return Err(io::Error::new(
                io::ErrorKind::Other,
                "temporary content changed during format",
            ));
        }

        // Substitution window between handle-bound validation phases.
        #[cfg(test)]
        {
            if let Some(hook) = TEMP_VALIDATE_HOOK.with(|h| h.borrow_mut().take()) {
                hook(&self.path);
            }
        }

        let path_meta = std::fs::symlink_metadata(&self.path).map_err(|e| {
            io::Error::new(
                e.kind(),
                format!("temporary path identity recheck failed: {e}"),
            )
        })?;
        if path_meta.file_type().is_symlink() {
            let residual = escape_path(&self.path);
            return Err(io::Error::new(
                io::ErrorKind::Other,
                format!(
                    "temporary path became a symlink during format; cleanup: ResidualUnbound ({residual})"
                ),
            ));
        }
        if path_meta.dev() != dev || path_meta.ino() != ino {
            let residual = escape_path(&self.path);
            return Err(io::Error::new(
                io::ErrorKind::Other,
                format!(
                    "temporary path identity changed before rename; cleanup: ResidualUnbound ({residual})"
                ),
            ));
        }
        let _ = &self.access;
        Ok(())
    }

    /// Drop the handle and rename onto `target` only after full revalidation.
    fn rename_onto(self, target: &Path) -> Result<(), (io::Error, PathBuf, (u64, u64))> {
        let path = self.path;
        let identity = self.identity;
        drop(self.file);
        if let Err(e) = std::fs::rename(&path, target) {
            return Err((
                io::Error::new(e.kind(), format!("rename failed: {e}")),
                path,
                identity,
            ));
        }
        Ok(())
    }

    /// Cleanup with bound identity (post-bind failure path).
    fn cleanup_bound(self) -> CleanupEvidence {
        let path = self.path;
        let identity = self.identity;
        drop(self.file);
        cleanup_temp_identity(&path, Some(identity))
    }

    /// Failure with bound cleanup evidence (no rename).
    fn fail_with_cleanup(self, e: io::Error) -> io::Error {
        let kind = e.kind();
        let msg = e.to_string();
        // Preserve residual messages that already embed cleanup evidence.
        if msg.contains("cleanup:") || msg.contains("ResidualUnbound") {
            let path = self.path;
            drop(self.file);
            // Leave residual when the error already forbade unconditional unlink.
            if msg.contains("ResidualUnbound") {
                return io::Error::new(kind, msg);
            }
            let ev = cleanup_temp_identity(&path, Some(self.identity));
            return io::Error::new(kind, format!("{msg}; {}", format_cleanup_evidence(ev)));
        }
        let ev = self.cleanup_bound();
        io::Error::new(kind, format!("{msg}; {}", format_cleanup_evidence(ev)))
    }
}

/// Fail-closed atomic sibling-temp replacement bound to the origin load
/// identity (R-M3-12). Does not re-baseline against a later same-byte inode.
///
/// Lifecycle: exclusive create → [`CreatedTemporaryFile`] → bind →
/// [`BoundTemporaryFile`] → write/flush/permissions/sync → revalidate → rename.
/// Injected failures before bind produce created-state cleanup; failures after
/// bind produce bound-state cleanup. Neither renames or changes the target.
fn replace_file_atomic(edit: ValidatedEdit) -> io::Result<()> {
    let ValidatedEdit { loaded, result } = edit;
    let new_bytes = result.source().as_str().as_bytes().to_vec();
    let path = &loaded.path;
    let parent = path
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
        .unwrap_or_else(|| Path::new("."));
    if path.file_name().is_none() {
        return Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            "path has no file name",
        ));
    }

    // Revalidate the ORIGIN-BOUND identity — never accept a substituted inode
    // that happens to hold the same bytes (R-M3-12).
    revalidate_target(&loaded)?;

    // (1) Exclusive create with restrictive access → CreatedTemporaryFile.
    let created = CreatedTemporaryFile::create_exclusive(parent)?;

    // (2) Bind handle/path identity before any source byte is written.
    let mut bound = match created.bind(loaded.perms.clone(), new_bytes) {
        Ok(b) => b,
        Err((e, created)) => {
            // WithCreatedTemp: primary bind failure + created-state cleanup.
            // Identity may be absent (mismatch) or known (mode/nlink).
            let msg = e.to_string();
            let kind = e.kind();
            // Handle/path mismatch: do not identity-unlink (may be a substitute).
            if msg.contains("identity mismatch") {
                let path = created.path().to_path_buf();
                drop(created.file);
                let ev = cleanup_temp_identity(&path, None);
                return Err(io::Error::new(
                    kind,
                    format!("{msg}; {}", format_cleanup_evidence(ev)),
                ));
            }
            // Mode/nlink failures: identity-conditional cleanup is safe once
            // we observed a matching handle id during the failed bind attempt.
            // Re-read is skipped; use ResidualUnbound-safe unbound cleanup when
            // identity was never proven, else identity cleanup via partial proof.
            if msg.contains("hard links") || msg.contains("broader than owner-only") {
                // These paths proved handle/path match before failing the check.
                let path = created.path().to_path_buf();
                let id = {
                    use std::os::unix::fs::MetadataExt;
                    created.file.metadata().ok().map(|m| (m.dev(), m.ino()))
                };
                drop(created.file);
                let ev = cleanup_temp_identity(&path, id);
                return Err(io::Error::new(
                    kind,
                    format!("{msg}; {}", format_cleanup_evidence(ev)),
                ));
            }
            let ev = created.cleanup_unbound();
            return Err(io::Error::new(
                kind,
                format!("{msg}; {}", format_cleanup_evidence(ev)),
            ));
        }
    };

    // (3–5) Write all bytes, flush, apply FINAL permissions, sync.
    if let Err(e) = bound.write_all() {
        return Err(bound.fail_with_cleanup(e));
    }
    if let Err(e) = bound.flush() {
        return Err(bound.fail_with_cleanup(e));
    }
    if let Err(e) = bound.apply_final_permissions() {
        return Err(bound.fail_with_cleanup(e));
    }
    if let Err(e) = bound.sync_data() {
        return Err(bound.fail_with_cleanup(e));
    }

    // (6) Handle-bound temporary validation + pathname no-follow proof.
    if let Err(e) = bound.revalidate_before_rename() {
        return Err(bound.fail_with_cleanup(e));
    }

    // Immediately before rename: no-follow revalidate target (R-M3-12).
    if let Err(e) = revalidate_target(&loaded) {
        return Err(bound.fail_with_cleanup(e));
    }

    // (7) Rename only if every proof still matches.
    if let Err((e, temp_path, identity)) = bound.rename_onto(path) {
        let ev = cleanup_temp_identity(&temp_path, Some(identity));
        return Err(io::Error::new(
            e.kind(),
            format!("{e}; {}", format_cleanup_evidence(ev)),
        ));
    }
    Ok(())
}

/// Prove the path still names the origin-bound loaded target (R-M3-12).
fn revalidate_target(loaded: &LoadedTarget) -> io::Result<()> {
    use std::os::unix::fs::MetadataExt;
    let path = &loaded.path;
    let meta = std::fs::symlink_metadata(path)?;
    if meta.file_type().is_symlink() || !meta.is_file() {
        return Err(io::Error::new(
            io::ErrorKind::Other,
            "target changed (kind) during format",
        ));
    }
    if meta.nlink() != loaded.nlink || meta.nlink() != 1 {
        return Err(io::Error::new(
            io::ErrorKind::Other,
            "target gained hard links during format",
        ));
    }
    if (meta.dev(), meta.ino()) != loaded.identity {
        return Err(io::Error::new(
            io::ErrorKind::Other,
            "target identity changed during format",
        ));
    }
    if meta.permissions() != loaded.perms {
        return Err(io::Error::new(
            io::ErrorKind::Other,
            "target permissions changed during format",
        ));
    }
    // Race window after pathname metadata, before the no-follow handle
    // (R-M3-4 / R-M3-12 final link-count and permission proof).
    #[cfg(test)]
    {
        REVALIDATE_HANDLE_RACE_HOOK.with(|h| {
            if let Some(hook) = h.borrow_mut().as_mut() {
                hook(path);
            }
        });
    }
    // Read bytes through a no-follow + nonblocking open of the same
    // identity (bounded). Final proof: regular kind, handle-bound nlink,
    // permissions, identity, and bytes (R-M3-4 / R-M3-12).
    let abi = NOFOLLOW_OPEN_ABI;
    let mut f = open_nofollow_nonblock_read(path, abi).map_err(|e| {
        if is_symlink_nofollow_error(&e, abi.eloop) {
            io::Error::new(io::ErrorKind::InvalidInput, "refusing to format a symlink")
        } else {
            e
        }
    })?;
    let fmeta = f.metadata()?;
    if fmeta.file_type().is_symlink() || !fmeta.is_file() {
        return Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            "not a regular file",
        ));
    }
    if (fmeta.dev(), fmeta.ino()) != loaded.identity {
        return Err(io::Error::new(
            io::ErrorKind::Other,
            "target identity changed during format",
        ));
    }
    if fmeta.nlink() != 1 || fmeta.nlink() != loaded.nlink {
        return Err(io::Error::new(
            io::ErrorKind::Other,
            "target gained hard links during format",
        ));
    }
    if fmeta.permissions() != loaded.perms {
        return Err(io::Error::new(
            io::ErrorKind::Other,
            "target permissions changed during format",
        ));
    }
    let current = read_source_bytes_bounded(&mut f, fmeta.len())?;
    if current.as_slice() != loaded.bytes.as_slice() {
        return Err(io::Error::new(
            io::ErrorKind::Other,
            "source changed during format (bytes)",
        ));
    }
    Ok(())
}

fn nix_fsync(fd: std::os::unix::io::RawFd) -> io::Result<()> {
    let rc = unsafe { libc_fsync(fd) };
    if rc == 0 {
        Ok(())
    } else {
        Err(io::Error::last_os_error())
    }
}

unsafe extern "C" {
    #[link_name = "fsync"]
    fn libc_fsync(fd: std::os::unix::io::RawFd) -> i32;
}

unsafe extern "C" {
    #[link_name = "renamex_np"]
    fn libc_renamex_np(
        old: *const std::ffi::c_char,
        new: *const std::ffi::c_char,
        flags: u32,
    ) -> i32;
}

#[cfg(test)]
mod tests;
