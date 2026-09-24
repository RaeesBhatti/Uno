//! Fail-closed production source layout gates (M3-plan §5).
//!
//! - Every owned `src/**/*.rs` file is at most 5,000 physical lines.
//! - Discovered paths must equal the exact owned-module inventory.
//! - Token-aware visibility inventory must equal a reviewed allowlist.
//!
//! Pure `std` only. Walker and scanner are private to this integration test.

use std::collections::{BTreeMap, BTreeSet};
use std::fs;
use std::path::{Path, PathBuf};

// ─────────────────────────── constants ───────────────────────────

const PHYSICAL_LINE_LIMIT: usize = 5_000;

/// Exact owned production modules after M3 reorganization (paths relative to `src/`).
const OWNED_SOURCE_INVENTORY: &[&str] = &[
    "ast.rs",
    "check/arith_overload.rs",
    "check/call.rs",
    "check/comparable.rs",
    "check/env.rs",
    "check/error.rs",
    "check/exhaust.rs",
    "check/fixed_width.rs",
    "check/flow.rs",
    "check/index_access.rs",
    "check/infer.rs",
    "check/mod.rs",
    "check/modules.rs",
    "check/intrinsics.rs",
    "check/pattern_util.rs",
    "check/relevant.rs",
    "check/stdlib.rs",
    "check/to_bool.rs",
    "check/to_string.rs",
    "check/ty.rs",
    "cli.rs",
    "cli/tests.rs",
    "codegen/emit.rs",
    "codegen/match_emit.rs",
    "codegen/mod.rs",
    "codegen/runtime_path.rs",
    "codegen/tail.rs",
    "diag.rs",
    "native/emit.rs",
    "native/link.rs",
    "native/match_emit.rs",
    "native/mod.rs",
    "native/shims.rs",
    "fmt.rs",
    "fmt/printer.rs",
    "fmt/printer/syntax.rs",
    "fmt/printer/syntax/measure.rs",
    "fmt/tests.rs",
    "lexer.rs",
    "lib.rs",
    "lsp/analysis/actions.rs",
    "lsp/analysis/highlights.rs",
    "lsp/analysis/mod.rs",
    "lsp/analysis/semantic.rs",
    "lsp/analysis/symbols.rs",
    "lsp/mod.rs",
    "lsp/protocol.rs",
    "lsp/server.rs",
    "lsp/tests.rs",
    "main.rs",
    "operator.rs",
    "parser/decl.rs",
    "parser/expr.rs",
    "parser/mod.rs",
    "parser/pat.rs",
    "parser/test_util.rs",
    "token.rs",
    "worker.rs",
];

/// Authorized §3.3 extraction records (exact ceiling additions).
const AUTHORIZED_PRINTER_MOVES: &[&str] = &[
    "src/fmt/printer.rs|crate::fmt::printer|pub(super)|method|Printer::emit_module",
    "src/fmt/printer.rs|crate::fmt::printer|pub(super)|method|Printer::finish",
    "src/fmt/printer.rs|crate::fmt::printer|pub(super)|method|Printer::measured_len",
    "src/fmt/printer.rs|crate::fmt::printer|pub(super)|method|Printer::new_emit",
    "src/fmt/printer.rs|crate::fmt::printer|pub(super)|method|Printer::new_measure",
    "src/fmt/printer.rs|crate::fmt::printer|pub(super)|struct|Printer",
    "src/fmt/printer/syntax.rs|crate::fmt::printer::syntax|pub(super)|method|Printer::emit_decl",
    "src/fmt/printer/syntax.rs|crate::fmt::printer::syntax|pub(super)|method|Printer::emit_import",
    "src/fmt/printer/syntax/measure.rs|crate::fmt::printer::syntax::measure|pub(super)|function|max_physical_segment_width",
    "src/fmt/printer/syntax/measure.rs|crate::fmt::printer::syntax::measure|pub(super)|method|Printer::advance_col_for_flat_expr",
    "src/fmt/printer/syntax/measure.rs|crate::fmt::printer::syntax::measure|pub(super)|method|Printer::measure_flat_bar_match",
    "src/fmt/printer/syntax/measure.rs|crate::fmt::printer::syntax::measure|pub(super)|method|Printer::measure_flat_expr",
    "src/fmt/printer/syntax/measure.rs|crate::fmt::printer::syntax::measure|pub(super)|method|Printer::measure_flat_match_arm",
    "src/fmt/printer/syntax/measure.rs|crate::fmt::printer::syntax::measure|pub(super)|method|Printer::measure_flat_pattern",
    "src/fmt/printer/syntax/measure.rs|crate::fmt::printer::syntax::measure|pub(super)|method|Printer::measure_flat_single_ctor_inline",
    "src/fmt/printer/syntax/measure.rs|crate::fmt::printer::syntax::measure|pub(super)|method|Printer::measure_flat_type",
    "src/fmt/printer/syntax/measure.rs|crate::fmt::printer::syntax::measure|pub(super)|method|Printer::pipeline_flat_exceeds_budget",
];

const ALLOWLIST_REL: &str = "tests/fixtures/source_visibility_allowlist.txt";

// ─────────────────────────── path helpers ───────────────────────────

fn manifest_dir() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
}

fn production_src_root() -> PathBuf {
    manifest_dir().join("src")
}

fn temp_workspace(label: &str) -> PathBuf {
    use std::sync::atomic::{AtomicU64, Ordering};
    static NEXT: AtomicU64 = AtomicU64::new(0);
    let id = NEXT.fetch_add(1, Ordering::Relaxed);
    let base = PathBuf::from(env!("CARGO_TARGET_TMPDIR"))
        .join("source_layout")
        .join(format!("{label}-{id}-{}", std::process::id()));
    fs::create_dir_all(&base).unwrap_or_else(|e| {
        panic!("create temp workspace {}: {e}", base.display());
    });
    base
}

fn rel_display(path: &Path) -> String {
    path.to_string_lossy().replace('\\', "/")
}

// ─────────────────────────── physical lines ───────────────────────────

/// Physical lines = LF count + 1 when non-empty and not LF-terminated.
fn physical_lines(bytes: &[u8]) -> usize {
    let lf_count = bytecount_lf(bytes);
    lf_count + usize::from(!bytes.is_empty() && !bytes.ends_with(b"\n"))
}

fn bytecount_lf(bytes: &[u8]) -> usize {
    bytes.iter().filter(|&&b| b == b'\n').count()
}

// ─────────────────────────── source walk ───────────────────────────

#[derive(Debug)]
struct DiscoveredFile {
    /// Path relative to the walked `src` root, `/`-separated (`fmt/printer.rs`).
    rel: String,
    bytes: Vec<u8>,
}

#[derive(Debug, Default)]
struct WalkResult {
    files: Vec<DiscoveredFile>,
    failures: Vec<String>,
}

/// Recursively walk `src_root` with `std::fs::read_dir`. Private to this file.
///
/// Symlinks are rejected (not followed). Unknown file types are rejected.
/// Every I/O / type error is collected with its path.
fn walk_src_tree(src_root: &Path) -> WalkResult {
    let mut out = WalkResult::default();
    if !src_root.exists() {
        out.failures.push(format!(
            "source root does not exist: {}",
            rel_display(src_root)
        ));
        return out;
    }
    walk_dir(src_root, src_root, &mut out);
    out.files.sort_by(|a, b| a.rel.cmp(&b.rel));
    out
}

fn walk_dir(src_root: &Path, dir: &Path, out: &mut WalkResult) {
    let entries = match fs::read_dir(dir) {
        Ok(rd) => rd,
        Err(e) => {
            out.failures
                .push(format!("read_dir failed for {}: {e}", rel_display(dir)));
            return;
        }
    };

    let mut collected: Vec<(PathBuf, fs::DirEntry)> = Vec::new();
    for entry in entries {
        match entry {
            Ok(ent) => collected.push((ent.path(), ent)),
            Err(e) => out.failures.push(format!(
                "read_dir entry failed under {}: {e}",
                rel_display(dir)
            )),
        }
    }
    collected.sort_by(|a, b| a.0.cmp(&b.0));

    for (path, ent) in collected {
        let ft = match ent.file_type() {
            Ok(ft) => ft,
            Err(e) => {
                out.failures
                    .push(format!("file_type failed for {}: {e}", rel_display(&path)));
                continue;
            }
        };

        if ft.is_symlink() {
            out.failures.push(format!(
                "symlink rejected (not followed): {}",
                rel_display(&path)
            ));
            continue;
        }

        if ft.is_dir() {
            // Prefer symlink_metadata so a replaced-with-symlink race cannot be followed.
            match fs::symlink_metadata(&path) {
                Ok(meta) if meta.file_type().is_symlink() => {
                    out.failures.push(format!(
                        "symlink rejected (not followed): {}",
                        rel_display(&path)
                    ));
                }
                Ok(meta) if meta.file_type().is_dir() => {
                    walk_dir(src_root, &path, out);
                }
                Ok(_) => {
                    out.failures.push(format!(
                        "unknown file type rejected: {}",
                        rel_display(&path)
                    ));
                }
                Err(e) => {
                    out.failures
                        .push(format!("metadata failed for {}: {e}", rel_display(&path)));
                }
            }
            continue;
        }

        if ft.is_file() {
            let rel = match path.strip_prefix(src_root) {
                Ok(r) => rel_display(r),
                Err(_) => {
                    out.failures.push(format!(
                        "path not under source root: {}",
                        rel_display(&path)
                    ));
                    continue;
                }
            };
            if !rel.ends_with(".rs") {
                // Non-Rust files under src are not part of the owned inventory;
                // ignore them only when they are ordinary files.
                continue;
            }
            match fs::read(&path) {
                Ok(bytes) => out.files.push(DiscoveredFile { rel, bytes }),
                Err(e) => out
                    .failures
                    .push(format!("read failed for {}: {e}", rel_display(&path))),
            }
            continue;
        }

        // Socket, fifo, device node, etc.
        out.failures.push(format!(
            "unknown file type rejected: {}",
            rel_display(&path)
        ));
    }
}

fn format_walk_failures(failures: &[String]) -> String {
    let mut lines = failures.to_vec();
    lines.sort();
    lines.join("\n")
}

// ─────────────────────────── line-limit evaluation ───────────────────────────

struct LineLimitReport {
    /// Sorted offender lines: `rel: N physical lines (limit 5000)`.
    offenders: Vec<String>,
    /// Paths of files that are not valid UTF-8.
    invalid_utf8: Vec<String>,
    discovered_rels: Vec<String>,
    failures: Vec<String>,
}

fn evaluate_line_limits(src_root: &Path) -> LineLimitReport {
    let walk = walk_src_tree(src_root);
    let mut report = LineLimitReport {
        offenders: Vec::new(),
        invalid_utf8: Vec::new(),
        discovered_rels: walk.files.iter().map(|f| f.rel.clone()).collect(),
        failures: walk.failures,
    };

    for file in &walk.files {
        if std::str::from_utf8(&file.bytes).is_err() {
            report.invalid_utf8.push(file.rel.clone());
        }
        let n = physical_lines(&file.bytes);
        if n > PHYSICAL_LINE_LIMIT {
            report.offenders.push(format!(
                "{}: {n} physical lines (limit {PHYSICAL_LINE_LIMIT})",
                file.rel
            ));
        }
    }
    report.offenders.sort();
    report.invalid_utf8.sort();
    report
}

fn assert_line_limits_ok(src_root: &Path) -> Result<(), String> {
    let report = evaluate_line_limits(src_root);
    let mut parts: Vec<String> = Vec::new();

    if !report.failures.is_empty() {
        parts.push(format!(
            "traversal/read failures:\n{}",
            format_walk_failures(&report.failures)
        ));
    }
    if report.discovered_rels.is_empty() {
        parts.push(format!(
            "zero .rs files discovered under {} (expected at least one)",
            rel_display(src_root)
        ));
    }
    if !report.invalid_utf8.is_empty() {
        parts.push(format!(
            "invalid UTF-8 in Rust sources:\n{}",
            report.invalid_utf8.join("\n")
        ));
    }
    if !report.offenders.is_empty() {
        parts.push(format!(
            "physical line limit offenders:\n{}",
            report.offenders.join("\n")
        ));
    }

    if parts.is_empty() {
        Ok(())
    } else {
        Err(parts.join("\n\n"))
    }
}

// ─────────────────────────── owned inventory ───────────────────────────

fn assert_owned_inventory(src_root: &Path) -> Result<(), String> {
    let walk = walk_src_tree(src_root);
    if !walk.failures.is_empty() {
        return Err(format!(
            "traversal/read failures:\n{}",
            format_walk_failures(&walk.failures)
        ));
    }
    if walk.files.is_empty() {
        return Err(format!(
            "zero .rs files discovered under {} (expected at least one)",
            rel_display(src_root)
        ));
    }

    let actual: BTreeSet<String> = walk.files.into_iter().map(|f| f.rel).collect();
    let expected: BTreeSet<String> = OWNED_SOURCE_INVENTORY
        .iter()
        .map(|s| (*s).to_string())
        .collect();

    let missing: Vec<&String> = expected.difference(&actual).collect();
    let unexpected: Vec<&String> = actual.difference(&expected).collect();

    if missing.is_empty() && unexpected.is_empty() {
        return Ok(());
    }

    let mut msg = String::from("owned-source inventory mismatch:\n");
    if !missing.is_empty() {
        msg.push_str("missing:\n");
        for p in missing {
            msg.push_str("  ");
            msg.push_str(p);
            msg.push('\n');
        }
    }
    if !unexpected.is_empty() {
        msg.push_str("unexpected:\n");
        for p in unexpected {
            msg.push_str("  ");
            msg.push_str(p);
            msg.push('\n');
        }
    }
    Err(msg)
}

// ─────────────────────────── symbol ownership ───────────────────────────

/// Exact single-owner assertions for reorganized symbols (M3-plan §6.1).
fn assert_symbol_owners(src_root: &Path) -> Result<(), String> {
    let walk = walk_src_tree(src_root);
    if !walk.failures.is_empty() {
        return Err(format!(
            "traversal/read failures while checking symbol owners:\n{}",
            format_walk_failures(&walk.failures)
        ));
    }

    let mut by_rel: BTreeMap<String, String> = BTreeMap::new();
    for f in &walk.files {
        match std::str::from_utf8(&f.bytes) {
            Ok(s) => {
                by_rel.insert(f.rel.clone(), s.to_string());
            }
            Err(_) => {
                return Err(format!(
                    "invalid UTF-8 while checking symbol owners: {}",
                    f.rel
                ));
            }
        }
    }

    // (symbol label, definition needle, sole allowed relative path)
    let checks: &[(&str, &str, &str)] = &[
        ("INDENT", "const INDENT", "fmt/printer.rs"),
        ("EmitMode", "enum EmitMode", "fmt/printer.rs"),
        (
            "line_is_only_indent",
            "fn line_is_only_indent",
            "fmt/printer.rs",
        ),
        ("has_trivia_in", "fn has_trivia_in", "fmt/printer.rs"),
        (
            "trivia_range_first",
            "fn trivia_range_first",
            "fmt/printer.rs",
        ),
        (
            "arg_element_start",
            "fn arg_element_start",
            "fmt/printer/syntax.rs",
        ),
        ("peel_parens", "fn peel_parens", "fmt/tests.rs"),
        (
            "balanced_outer_syntax_aware",
            "fn balanced_outer_syntax_aware",
            "fmt/tests.rs",
        ),
        ("libc_mkfifo", "fn libc_mkfifo", "cli/tests.rs"),
    ];

    let mut errors: Vec<String> = Vec::new();
    for &(label, needle, owner) in checks {
        let mut found: Vec<String> = Vec::new();
        for (rel, text) in &by_rel {
            if text.lines().any(|line| {
                let t = line.trim_start();
                t.starts_with(needle)
                    || t.starts_with(&format!("pub(super) {needle}"))
                    || t.starts_with(&format!("pub(crate) {needle}"))
                    || t.starts_with(&format!("pub {needle}"))
            }) {
                found.push(rel.clone());
            }
        }
        found.sort();
        match found.as_slice() {
            [only] if only == owner => {}
            [] => errors.push(format!(
                "{label}: definition `{needle}` not found (expected sole owner {owner})"
            )),
            other => errors.push(format!(
                "{label}: expected sole owner {owner}, found: {}",
                other.join(", ")
            )),
        }
    }

    if errors.is_empty() {
        Ok(())
    } else {
        Err(format!(
            "symbol ownership violations:\n{}",
            errors.join("\n")
        ))
    }
}

// ─────────────────────────── token-aware visibility scanner ───────────────────────────

#[derive(Debug, Clone, PartialEq, Eq)]
enum Tok {
    Ident(String),
    /// Raw punctuation / operator glyph sequence kept as a single char for structure.
    Punct(char),
    Lifetime(String),
}

struct Lexer<'a> {
    src: &'a str,
    bytes: &'a [u8],
    i: usize,
}

impl<'a> Lexer<'a> {
    fn new(src: &'a str) -> Self {
        Self {
            src,
            bytes: src.as_bytes(),
            i: 0,
        }
    }

    fn tokenize(&mut self) -> Result<Vec<Tok>, String> {
        let mut toks = Vec::new();
        while self.i < self.bytes.len() {
            let b = self.bytes[self.i];
            if b.is_ascii_whitespace() {
                self.i += 1;
                continue;
            }
            // Line comment
            if b == b'/' && self.peek(1) == Some(b'/') {
                self.i += 2;
                while self.i < self.bytes.len() && self.bytes[self.i] != b'\n' {
                    self.i += 1;
                }
                continue;
            }
            // Block comment (Rust nests)
            if b == b'/' && self.peek(1) == Some(b'*') {
                self.skip_block_comment()?;
                continue;
            }
            // Raw / byte / c strings and ordinary strings / chars
            if self.try_skip_string_like()? {
                continue;
            }
            // Lifetime or char — try_skip_string_like handles char; lifetimes here
            if b == b'\'' {
                // char should have been consumed; treat as lifetime
                self.i += 1;
                let start = self.i;
                if self.i < self.bytes.len() && self.bytes[self.i] == b'_' {
                    self.i += 1;
                }
                while self.i < self.bytes.len() {
                    let c = self.bytes[self.i];
                    if c.is_ascii_alphanumeric() || c == b'_' {
                        self.i += 1;
                    } else {
                        break;
                    }
                }
                if start == self.i {
                    return Err(format!(
                        "stray '\'' at byte offset {} (not a lifetime or char)",
                        start.saturating_sub(1)
                    ));
                }
                let name = self.src[start..self.i].to_string();
                toks.push(Tok::Lifetime(name));
                continue;
            }
            // Identifier
            if is_ident_start(b) {
                let start = self.i;
                self.i += 1;
                while self.i < self.bytes.len() && is_ident_continue(self.bytes[self.i]) {
                    self.i += 1;
                }
                // Suffix string/byte string after ident? e.g. not applicable — `b"..."` handled earlier
                toks.push(Tok::Ident(self.src[start..self.i].to_string()));
                continue;
            }
            // Number — skip as non-structural (not needed for visibility)
            if b.is_ascii_digit() {
                self.i += 1;
                while self.i < self.bytes.len() {
                    let c = self.bytes[self.i];
                    if c.is_ascii_alphanumeric() || c == b'_' || c == b'.' {
                        self.i += 1;
                    } else {
                        break;
                    }
                }
                continue;
            }
            // Punctuation
            let ch = self.src[self.i..].chars().next().unwrap();
            self.i += ch.len_utf8();
            toks.push(Tok::Punct(ch));
        }
        Ok(toks)
    }

    fn peek(&self, ahead: usize) -> Option<u8> {
        self.bytes.get(self.i + ahead).copied()
    }

    fn skip_block_comment(&mut self) -> Result<(), String> {
        // Assumes currently at '/' of '/*'
        self.i += 2;
        let mut depth = 1usize;
        while self.i < self.bytes.len() {
            if self.bytes[self.i] == b'/' && self.peek(1) == Some(b'*') {
                self.i += 2;
                depth += 1;
                continue;
            }
            if self.bytes[self.i] == b'*' && self.peek(1) == Some(b'/') {
                self.i += 2;
                depth -= 1;
                if depth == 0 {
                    return Ok(());
                }
                continue;
            }
            self.i += 1;
        }
        Err("unterminated block comment".into())
    }

    /// Skip string/char/raw/byte/c-string literals. Returns Ok(true) if skipped.
    fn try_skip_string_like(&mut self) -> Result<bool, String> {
        let b = self.bytes[self.i];

        // Optional prefixes: b, c, br, cr, r  (byte/c then raw)
        let mut j = self.i;
        let mut is_byte = false;
        let mut is_c = false;
        if self.bytes[j] == b'b' {
            is_byte = true;
            j += 1;
        } else if self.bytes[j] == b'c' {
            is_c = true;
            j += 1;
        }
        let mut is_raw = false;
        if j < self.bytes.len() && self.bytes[j] == b'r' {
            is_raw = true;
            j += 1;
        }

        if is_raw {
            // r###"..."### / br###"..."###
            let mut hashes = 0usize;
            while j < self.bytes.len() && self.bytes[j] == b'#' {
                hashes += 1;
                j += 1;
            }
            if j >= self.bytes.len() || self.bytes[j] != b'"' {
                return Ok(false);
            }
            self.i = j + 1;
            let close = format!("\"{}", "#".repeat(hashes));
            let rest = &self.src[self.i..];
            match rest.find(&close) {
                Some(pos) => {
                    self.i += pos + close.len();
                    Ok(true)
                }
                None => Err("unterminated raw string literal".into()),
            }
        } else if j < self.bytes.len() && self.bytes[j] == b'"' {
            // "..." / b"..." / c"..."
            if is_byte || is_c {
                if j != self.i + 1 {
                    return Ok(false);
                }
            } else if j != self.i || b != b'"' {
                return Ok(false);
            }
            self.i = j + 1;
            self.skip_ordinary_string()?;
            Ok(true)
        } else if (is_byte || is_c) && j < self.bytes.len() && self.bytes[j] == b'\'' {
            // b'...' / c'...'
            self.i = j;
            self.skip_char_literal()
        } else if b == b'\'' {
            self.skip_char_literal()
        } else {
            Ok(false)
        }
    }

    /// Skip a char literal at `self.i` pointing at `'`. Returns Ok(true) if it was a char.
    fn skip_char_literal(&mut self) -> Result<bool, String> {
        let save = self.i;
        if self.i >= self.bytes.len() || self.bytes[self.i] != b'\'' {
            return Ok(false);
        }
        self.i += 1;
        if self.i >= self.bytes.len() {
            self.i = save;
            return Ok(false);
        }
        if self.bytes[self.i] == b'\\' {
            self.i += 1;
            if self.i < self.bytes.len() && self.bytes[self.i] == b'u' {
                self.i += 1;
                if self.i < self.bytes.len() && self.bytes[self.i] == b'{' {
                    self.i += 1;
                    while self.i < self.bytes.len() && self.bytes[self.i] != b'}' {
                        self.i += 1;
                    }
                    if self.i < self.bytes.len() {
                        self.i += 1;
                    }
                }
            } else if self.i < self.bytes.len() {
                self.i += 1;
            }
            if self.i < self.bytes.len() && self.bytes[self.i] == b'\'' {
                self.i += 1;
                return Ok(true);
            }
            self.i = save;
            return Ok(false);
        }
        let ch = self.src[self.i..].chars().next().unwrap();
        let after = self.i + ch.len_utf8();
        if after < self.bytes.len() && self.bytes[after] == b'\'' {
            self.i = after + 1;
            return Ok(true);
        }
        self.i = save;
        Ok(false)
    }

    fn skip_ordinary_string(&mut self) -> Result<(), String> {
        while self.i < self.bytes.len() {
            match self.bytes[self.i] {
                b'\\' => {
                    self.i += 1;
                    if self.i < self.bytes.len() {
                        self.i += 1;
                    }
                }
                b'"' => {
                    self.i += 1;
                    return Ok(());
                }
                _ => self.i += 1,
            }
        }
        Err("unterminated string literal".into())
    }
}

fn is_ident_start(b: u8) -> bool {
    b.is_ascii_alphabetic() || b == b'_'
}

fn is_ident_continue(b: u8) -> bool {
    b.is_ascii_alphanumeric() || b == b'_'
}

#[derive(Debug, Clone)]
enum FrameKind {
    Module,
    Impl { self_name: String },
    StructNamed { name: String },
    StructTuple { name: String, field_index: usize },
    Enum,
    Trait,
    Foreign,
}

#[derive(Debug, Clone)]
struct Frame {
    kind: FrameKind,
    /// Brace/paren/bracket depth delta tracking: we push on `{` `(` `[` with kind.
    open: char,
}

struct VisScanner<'a> {
    toks: &'a [Tok],
    i: usize,
    /// Semantic module path stack (crate::fmt::printer).
    module_path: Vec<String>,
    /// File path for records: `src/fmt/printer.rs`.
    file_path: String,
    stack: Vec<Frame>,
    records: Vec<String>,
    errors: Vec<String>,
}

impl<'a> VisScanner<'a> {
    fn run(
        file_path: String,
        file_module: &str,
        toks: &'a [Tok],
    ) -> Result<Vec<String>, Vec<String>> {
        let module_path: Vec<String> = if file_module == "crate" {
            vec!["crate".into()]
        } else {
            file_module.split("::").map(str::to_string).collect()
        };
        let mut s = VisScanner {
            toks,
            i: 0,
            module_path,
            file_path,
            stack: Vec::new(),
            records: Vec::new(),
            errors: Vec::new(),
        };
        s.scan_items();
        if s.errors.is_empty() {
            Ok(s.records)
        } else {
            Err(s.errors)
        }
    }

    fn module_path_str(&self) -> String {
        self.module_path.join("::")
    }

    fn cur(&self) -> Option<&Tok> {
        self.toks.get(self.i)
    }

    fn at_ident(&self, name: &str) -> bool {
        matches!(self.cur(), Some(Tok::Ident(s)) if s == name)
    }

    fn at_punct(&self, c: char) -> bool {
        matches!(self.cur(), Some(Tok::Punct(p)) if *p == c)
    }

    fn bump(&mut self) {
        self.i += 1;
    }

    fn emit(&mut self, visibility: &str, kind: &str, qualified: &str) {
        self.records.push(format!(
            "{}|{}|{}|{}|{}",
            self.file_path,
            self.module_path_str(),
            visibility,
            kind,
            qualified
        ));
    }

    fn scan_items(&mut self) {
        while self.i < self.toks.len() {
            // Skip inner/outer attributes
            if self.at_punct('#') {
                if let Err(e) = self.skip_attribute() {
                    self.errors.push(e);
                    return;
                }
                continue;
            }

            // Visibility item
            if self.at_ident("pub") {
                self.scan_vis_item();
                continue;
            }

            // Structural forms that open scopes without necessarily being pub
            if self.at_ident("mod") {
                self.scan_mod(None);
                continue;
            }
            if self.at_ident("impl") {
                self.scan_impl();
                continue;
            }
            if self.at_ident("struct") {
                self.scan_struct(None);
                continue;
            }
            if self.at_ident("enum") {
                self.scan_enum(None);
                continue;
            }
            if self.at_ident("union") {
                self.scan_union(None);
                continue;
            }
            if self.at_ident("trait") {
                self.scan_trait(None);
                continue;
            }
            if self.at_ident("extern") {
                self.scan_extern(None);
                continue;
            }
            if self.at_ident("fn")
                || self.at_ident("const")
                || self.at_ident("static")
                || self.at_ident("type")
                || self.at_ident("use")
                || self.at_ident("macro_rules")
                || self.at_ident("macro")
            {
                // Private item — skip its body carefully
                self.skip_private_item_head();
                continue;
            }

            // Brace / paren groups that don't start items
            if self.at_punct('{') {
                self.skip_balanced('{', '}');
                continue;
            }
            if self.at_punct('(') {
                self.skip_balanced('(', ')');
                continue;
            }
            if self.at_punct('[') {
                self.skip_balanced('[', ']');
                continue;
            }

            self.bump();
        }
    }

    fn skip_attribute(&mut self) -> Result<(), String> {
        // #![...] or #[...]
        self.bump(); // #
        if self.at_punct('!') {
            self.bump();
        }
        if !self.at_punct('[') {
            return Err(format!(
                "{}: expected `[` after `#` in attribute",
                self.file_path
            ));
        }
        self.skip_balanced('[', ']');
        Ok(())
    }

    fn parse_visibility(&mut self) -> String {
        // current token is `pub`
        self.bump();
        if !self.at_punct('(') {
            return "pub".into();
        }
        self.bump(); // (
        let mut inner: Vec<String> = Vec::new();
        let mut depth = 1i32;
        while self.i < self.toks.len() && depth > 0 {
            match &self.toks[self.i] {
                Tok::Punct('(') => {
                    depth += 1;
                    inner.push("(".into());
                    self.bump();
                }
                Tok::Punct(')') => {
                    depth -= 1;
                    if depth == 0 {
                        self.bump();
                        break;
                    }
                    inner.push(")".into());
                    self.bump();
                }
                Tok::Punct(c) => {
                    inner.push(c.to_string());
                    self.bump();
                }
                Tok::Ident(s) => {
                    inner.push(s.clone());
                    self.bump();
                }
                Tok::Lifetime(s) => {
                    inner.push(format!("'{s}"));
                    self.bump();
                }
            }
        }
        // Normalize: join with no spaces except after `in`
        let compact = normalize_vis_inner(&inner);
        format!("pub({compact})")
    }

    fn scan_vis_item(&mut self) {
        let vis = self.parse_visibility();
        // Skip attributes between vis and item? Rare; also async/const/unsafe/extern/default
        while self.at_punct('#') {
            if let Err(e) = self.skip_attribute() {
                self.errors.push(e);
                return;
            }
        }

        // Field in aggregate context?
        if let Some(rec) = self.try_scan_field(&vis) {
            self.emit(&vis, &rec.0, &rec.1);
            return;
        }

        // Qualifiers before item kind
        self.skip_item_qualifiers();

        if self.at_ident("fn") {
            self.bump();
            let name = self
                .expect_ident_name()
                .unwrap_or_else(|| "<unknown>".into());
            let kind = if self.in_impl() || self.in_trait() {
                "method"
            } else {
                "function"
            };
            let q = if let Some(self_name) = self.impl_self_name() {
                format!("{self_name}::{name}")
            } else {
                name
            };
            self.emit(&vis, kind, &q);
            self.skip_after_fn_sig();
            return;
        }
        if self.at_ident("struct") {
            self.scan_struct(Some(vis));
            return;
        }
        if self.at_ident("enum") {
            self.scan_enum(Some(vis));
            return;
        }
        if self.at_ident("union") {
            self.scan_union(Some(vis));
            return;
        }
        if self.at_ident("type") {
            self.bump();
            let name = self
                .expect_ident_name()
                .unwrap_or_else(|| "<unknown>".into());
            self.emit(&vis, "type", &name);
            self.skip_until_semi_or_brace();
            return;
        }
        if self.at_ident("const") {
            // const fn already handled by qualifiers+fn; here: const ITEM
            self.bump();
            if self.at_ident("fn") {
                // pub const fn
                self.bump();
                let name = self
                    .expect_ident_name()
                    .unwrap_or_else(|| "<unknown>".into());
                let kind = if self.in_impl() || self.in_trait() {
                    "method"
                } else {
                    "function"
                };
                let q = if let Some(self_name) = self.impl_self_name() {
                    format!("{self_name}::{name}")
                } else {
                    name
                };
                self.emit(&vis, kind, &q);
                self.skip_after_fn_sig();
                return;
            }
            let name = self
                .expect_ident_name()
                .unwrap_or_else(|| "<unknown>".into());
            let q = if let Some(self_name) = self.impl_self_name() {
                format!("{self_name}::{name}")
            } else {
                name
            };
            self.emit(&vis, "const", &q);
            self.skip_until_semi_or_brace();
            return;
        }
        if self.at_ident("static") {
            self.bump();
            // static mut NAME
            if self.at_ident("mut") {
                self.bump();
            }
            let name = self
                .expect_ident_name()
                .unwrap_or_else(|| "<unknown>".into());
            self.emit(&vis, "static", &name);
            self.skip_until_semi_or_brace();
            return;
        }
        if self.at_ident("trait") {
            self.scan_trait(Some(vis));
            return;
        }
        if self.at_ident("use") {
            self.bump();
            let name = self.scan_use_name();
            self.emit(&vis, "use", &name);
            self.skip_until_semi_or_brace();
            return;
        }
        if self.at_ident("mod") {
            self.scan_mod(Some(vis));
            return;
        }
        if self.at_ident("macro_rules") {
            self.bump();
            if self.at_punct('!') {
                self.bump();
            }
            let name = self
                .expect_ident_name()
                .unwrap_or_else(|| "<unknown>".into());
            self.emit(&vis, "macro", &name);
            if self.at_punct('{') {
                self.skip_balanced('{', '}');
            }
            return;
        }
        if self.at_ident("macro") {
            self.bump();
            let name = self
                .expect_ident_name()
                .unwrap_or_else(|| "<unknown>".into());
            self.emit(&vis, "macro", &name);
            self.skip_until_semi_or_brace();
            return;
        }
        if self.at_ident("extern") {
            self.scan_extern(Some(vis));
            return;
        }

        // Unrecognized public sequence — record as unknown and advance one token to make progress
        let hint = match self.cur() {
            Some(Tok::Ident(s)) => s.clone(),
            Some(Tok::Punct(c)) => c.to_string(),
            Some(Tok::Lifetime(s)) => format!("'{s}"),
            None => "<eof>".into(),
        };
        self.emit(&vis, "unknown", &hint);
        self.bump();
    }

    fn try_scan_field(&mut self, _vis: &str) -> Option<(String, String)> {
        // Named field: IDENT : ...
        // Tuple field: type-like tokens not starting with item keywords
        let in_named = self.stack.iter().rev().find_map(|f| match &f.kind {
            FrameKind::StructNamed { name, .. } if f.open == '{' => Some(name.clone()),
            _ => None,
        });
        let in_tuple = self.stack.iter().rev().find_map(|f| match &f.kind {
            FrameKind::StructTuple { name, .. } if f.open == '(' => Some(name.clone()),
            _ => None,
        });

        if let Some(struct_name) = in_named {
            // Skip qualifiers? fields don't have them
            if let Some(Tok::Ident(field)) = self.cur() {
                let field = field.clone();
                // Not an item keyword used as field name is fine; check next is `:`
                let next = self.toks.get(self.i + 1);
                if matches!(next, Some(Tok::Punct(':'))) {
                    self.bump(); // field name
                    // leave `:` and type for outer skip — consume through comma or close at this level
                    self.skip_field_type();
                    return Some(("field".into(), format!("{struct_name}::{field}")));
                }
            }
            return None;
        }

        if let Some(struct_name) = in_tuple {
            // Tuple field: anything that isn't `)` — consume one type
            if self.at_punct(')') {
                return None;
            }
            // Reject item keywords that shouldn't appear as tuple fields mid-list? Still a field if pub Type
            if self.at_ident("fn")
                || self.at_ident("struct")
                || self.at_ident("enum")
                || self.at_ident("const")
                || self.at_ident("type")
                || self.at_ident("static")
                || self.at_ident("use")
                || self.at_ident("mod")
                || self.at_ident("trait")
                || self.at_ident("impl")
            {
                return None;
            }
            let idx = self.current_tuple_field_index();
            self.skip_field_type();
            self.bump_tuple_field_index();
            return Some(("tuple_field".into(), format!("{struct_name}::{idx}")));
        }

        None
    }

    fn skip_field_type(&mut self) {
        // Consume until `,` or matching close at field list level, tracking nested groups.
        let mut depth_paren = 0i32;
        let mut depth_brace = 0i32;
        let mut depth_brack = 0i32;
        while self.i < self.toks.len() {
            match self.cur() {
                Some(Tok::Punct('(')) => {
                    depth_paren += 1;
                    self.bump();
                }
                Some(Tok::Punct(')')) => {
                    if depth_paren == 0 && depth_brace == 0 && depth_brack == 0 {
                        break;
                    }
                    depth_paren -= 1;
                    self.bump();
                }
                Some(Tok::Punct('{')) => {
                    depth_brace += 1;
                    self.bump();
                }
                Some(Tok::Punct('}')) => {
                    if depth_paren == 0 && depth_brace == 0 && depth_brack == 0 {
                        break;
                    }
                    depth_brace -= 1;
                    self.bump();
                }
                Some(Tok::Punct('[')) => {
                    depth_brack += 1;
                    self.bump();
                }
                Some(Tok::Punct(']')) => {
                    if depth_paren == 0 && depth_brace == 0 && depth_brack == 0 {
                        break;
                    }
                    depth_brack -= 1;
                    self.bump();
                }
                Some(Tok::Punct(','))
                    if depth_paren == 0 && depth_brace == 0 && depth_brack == 0 =>
                {
                    self.bump();
                    break;
                }
                _ => self.bump(),
            }
        }
    }

    fn bump_tuple_field_index(&mut self) {
        for f in self.stack.iter_mut().rev() {
            if let FrameKind::StructTuple { field_index, .. } = &mut f.kind {
                *field_index += 1;
                return;
            }
        }
    }

    fn current_tuple_field_index(&self) -> usize {
        for f in self.stack.iter().rev() {
            if let FrameKind::StructTuple { field_index, .. } = &f.kind {
                return *field_index;
            }
        }
        0
    }

    fn skip_item_qualifiers(&mut self) {
        loop {
            if self.at_ident("default")
                || self.at_ident("const")
                || self.at_ident("async")
                || self.at_ident("unsafe")
                || self.at_ident("auto")
            {
                // `const` may be the item kind itself; peek ahead carefully.
                if self.at_ident("const") {
                    let next = self.toks.get(self.i + 1);
                    // const fn / const async / const unsafe → qualifier
                    if matches!(next, Some(Tok::Ident(s)) if s == "fn" || s == "async" || s == "unsafe")
                    {
                        self.bump();
                        continue;
                    }
                    // else const ITEM
                    break;
                }
                self.bump();
                continue;
            }
            if self.at_ident("extern") {
                // extern "C" fn
                let next = self.toks.get(self.i + 1);
                if matches!(next, Some(Tok::Ident(s)) if s == "fn")
                    || matches!(next, Some(Tok::Ident(s)) if s == "unsafe")
                {
                    self.bump();
                    continue;
                }
                // extern "C" { — not a qualifier for fn; leave to item
                // But `extern "C" fn` has a string already skipped by lexer... string is gone.
                // After extern, optional ABI was a string (skipped), so next is fn.
                // If next is `{` or ident crate — item.
                break;
            }
            break;
        }
        // unsafe already handled; handle `extern` ABI already skipped as string
        if self.at_ident("extern") {
            // If followed by fn (string skipped), treat as qualifier
            if matches!(self.toks.get(self.i + 1), Some(Tok::Ident(s)) if s == "fn") {
                self.bump();
            }
        }
    }

    fn scan_mod(&mut self, vis: Option<String>) {
        self.bump(); // mod
        let name = self
            .expect_ident_name()
            .unwrap_or_else(|| "<unknown>".into());
        if let Some(v) = vis {
            self.emit(&v, "module", &name);
        }
        if self.at_punct(';') {
            self.bump();
            return;
        }
        if self.at_punct('{') {
            self.bump();
            self.module_path.push(name);
            self.stack.push(Frame {
                kind: FrameKind::Module,
                open: '{',
            });
            self.scan_until_frame_close();
            self.stack.pop();
            self.module_path.pop();
        }
    }

    fn scan_impl(&mut self) {
        self.bump(); // impl
        // Skip generics
        if self.at_punct('<') {
            self.skip_balanced('<', '>');
        }
        if self.at_ident("const") {
            self.bump();
        }
        // Optional trait path then `for`
        let self_name = self.parse_impl_self_name();
        if self.at_punct('{') {
            self.bump();
            self.stack.push(Frame {
                kind: FrameKind::Impl { self_name },
                open: '{',
            });
            self.scan_until_frame_close();
            self.stack.pop();
        }
    }

    fn parse_impl_self_name(&mut self) -> String {
        // Parse either `Type` or `Trait for Type`. Types may be paths, refs, etc.
        // Strategy: read tokens until `{` or `;`, detect `for`, take last path ident before `{`
        // as Self when `for` present; else first path-like head.
        let start = self.i;
        let mut for_pos: Option<usize> = None;
        let mut depth_angle = 0i32;
        let mut depth_paren = 0i32;
        while self.i < self.toks.len() {
            match self.cur() {
                Some(Tok::Punct('{')) | Some(Tok::Punct(';'))
                    if depth_angle == 0 && depth_paren == 0 =>
                {
                    break;
                }
                Some(Tok::Ident(s)) if s == "for" && depth_angle == 0 && depth_paren == 0 => {
                    for_pos = Some(self.i);
                    self.bump();
                }
                Some(Tok::Punct('<')) => {
                    depth_angle += 1;
                    self.bump();
                }
                Some(Tok::Punct('>')) => {
                    depth_angle -= 1;
                    self.bump();
                }
                Some(Tok::Punct('(')) => {
                    depth_paren += 1;
                    self.bump();
                }
                Some(Tok::Punct(')')) => {
                    depth_paren -= 1;
                    self.bump();
                }
                _ => self.bump(),
            }
        }
        let end = self.i;
        let slice = &self.toks[start..end];
        let region = if let Some(fp) = for_pos {
            // Self type after `for`
            let after = fp + 1 - start;
            if after < slice.len() {
                &slice[after..]
            } else {
                slice
            }
        } else {
            slice
        };
        first_type_name(region).unwrap_or_else(|| "Self".into())
    }

    fn scan_struct(&mut self, vis: Option<String>) {
        self.bump(); // struct
        let name = self
            .expect_ident_name()
            .unwrap_or_else(|| "<unknown>".into());
        if let Some(v) = vis {
            self.emit(&v, "struct", &name);
        }
        if self.at_punct('<') {
            self.skip_balanced('<', '>');
        }
        // where clause — skip until `{` `(` `;`
        while self.i < self.toks.len()
            && !self.at_punct('{')
            && !self.at_punct('(')
            && !self.at_punct(';')
        {
            if self.at_punct('<') {
                self.skip_balanced('<', '>');
            } else {
                self.bump();
            }
        }
        if self.at_punct(';') {
            self.bump();
            return;
        }
        if self.at_punct('{') {
            self.bump();
            self.stack.push(Frame {
                kind: FrameKind::StructNamed { name },
                open: '{',
            });
            self.scan_until_frame_close();
            self.stack.pop();
            return;
        }
        if self.at_punct('(') {
            self.bump();
            self.stack.push(Frame {
                kind: FrameKind::StructTuple {
                    name,
                    field_index: 0,
                },
                open: '(',
            });
            self.scan_until_frame_close();
            self.stack.pop();
            // optional where + ;
            while self.i < self.toks.len() && !self.at_punct(';') && !self.at_punct('{') {
                self.bump();
            }
            if self.at_punct(';') {
                self.bump();
            }
        }
    }

    fn scan_enum(&mut self, vis: Option<String>) {
        self.bump(); // enum
        let name = self
            .expect_ident_name()
            .unwrap_or_else(|| "<unknown>".into());
        if let Some(v) = vis {
            self.emit(&v, "enum", &name);
        }
        if self.at_punct('<') {
            self.skip_balanced('<', '>');
        }
        while self.i < self.toks.len() && !self.at_punct('{') && !self.at_punct(';') {
            self.bump();
        }
        if self.at_punct('{') {
            self.bump();
            let _ = name;
            self.stack.push(Frame {
                kind: FrameKind::Enum,
                open: '{',
            });
            // Enum variants are not individually `pub`-marked; still scan the body
            // so nested public items are not silently dropped.
            self.scan_until_frame_close();
            self.stack.pop();
        }
    }

    fn scan_union(&mut self, vis: Option<String>) {
        self.bump(); // union
        let name = self
            .expect_ident_name()
            .unwrap_or_else(|| "<unknown>".into());
        if let Some(v) = vis {
            self.emit(&v, "union", &name);
        }
        while self.i < self.toks.len() && !self.at_punct('{') && !self.at_punct(';') {
            self.bump();
        }
        if self.at_punct('{') {
            self.bump();
            self.stack.push(Frame {
                kind: FrameKind::StructNamed { name },
                open: '{',
            });
            self.scan_until_frame_close();
            self.stack.pop();
        }
    }

    fn scan_trait(&mut self, vis: Option<String>) {
        self.bump(); // trait
        let name = self
            .expect_ident_name()
            .unwrap_or_else(|| "<unknown>".into());
        if let Some(v) = vis {
            self.emit(&v, "trait", &name);
        }
        while self.i < self.toks.len() && !self.at_punct('{') && !self.at_punct(';') {
            if self.at_punct('<') {
                self.skip_balanced('<', '>');
            } else {
                self.bump();
            }
        }
        if self.at_punct('{') {
            self.bump();
            let _ = name;
            self.stack.push(Frame {
                kind: FrameKind::Trait,
                open: '{',
            });
            self.scan_until_frame_close();
            self.stack.pop();
        }
    }

    fn scan_extern(&mut self, vis: Option<String>) {
        // extern "C" { ... }  or  extern crate  or  already handled extern fn via qualifiers
        self.bump(); // extern
        // ABI string already stripped by lexer
        if self.at_ident("crate") {
            self.bump();
            let name = self
                .expect_ident_name()
                .unwrap_or_else(|| "<unknown>".into());
            if let Some(v) = vis {
                self.emit(&v, "unknown", &format!("extern_crate::{name}"));
            }
            if self.at_punct(';') {
                self.bump();
            }
            return;
        }
        if self.at_ident("fn") {
            // pub extern fn — treat as function
            self.bump();
            let name = self
                .expect_ident_name()
                .unwrap_or_else(|| "<unknown>".into());
            if let Some(v) = vis {
                let kind = if self.in_impl() { "method" } else { "function" };
                self.emit(&v, kind, &name);
            }
            self.skip_after_fn_sig();
            return;
        }
        if self.at_punct('{') {
            if let Some(v) = vis {
                self.emit(&v, "unknown", "extern_block");
            }
            self.bump();
            self.stack.push(Frame {
                kind: FrameKind::Foreign,
                open: '{',
            });
            self.scan_until_frame_close();
            self.stack.pop();
        }
    }

    fn scan_until_frame_close(&mut self) {
        let frame_open = self.stack.last().map(|f| f.open).unwrap_or('{');
        let close = match frame_open {
            '{' => '}',
            '(' => ')',
            '[' => ']',
            '<' => '>',
            _ => '}',
        };
        while self.i < self.toks.len() {
            if self.at_punct(close) {
                // Only close if this is our frame's closer at depth 0 of nested same...
                // We don't nest same frame without pushing; nested groups use skip_balanced
                // or recursive scan. When we see close at this level, it's ours if we didn't
                // open nested via stack.
                self.bump();
                return;
            }
            if self.at_punct('#') {
                if let Err(e) = self.skip_attribute() {
                    self.errors.push(e);
                    return;
                }
                continue;
            }
            if self.at_ident("pub") {
                self.scan_vis_item();
                continue;
            }
            if self.at_ident("mod") {
                self.scan_mod(None);
                continue;
            }
            if self.at_ident("impl") {
                self.scan_impl();
                continue;
            }
            if self.at_ident("struct") {
                self.scan_struct(None);
                continue;
            }
            if self.at_ident("enum") {
                self.scan_enum(None);
                continue;
            }
            if self.at_ident("union") {
                self.scan_union(None);
                continue;
            }
            if self.at_ident("trait") {
                self.scan_trait(None);
                continue;
            }
            if self.at_ident("fn")
                || self.at_ident("const")
                || self.at_ident("static")
                || self.at_ident("type")
                || self.at_ident("use")
                || self.at_ident("macro_rules")
                || self.at_ident("macro")
                || self.at_ident("extern")
            {
                self.skip_private_item_head();
                continue;
            }
            if self.at_punct('{') {
                self.skip_balanced('{', '}');
                continue;
            }
            if self.at_punct('(') {
                // Inside tuple struct field list, free `(` is nested type; skip balanced
                // unless we are in StructTuple and this is... we already opened the tuple.
                self.skip_balanced('(', ')');
                continue;
            }
            if self.at_punct('[') {
                self.skip_balanced('[', ']');
                continue;
            }
            // In named struct, private fields: IDENT :
            if matches!(
                self.stack.last().map(|f| &f.kind),
                Some(FrameKind::StructNamed { .. })
            ) {
                if let Some(Tok::Ident(_)) = self.cur() {
                    if matches!(self.toks.get(self.i + 1), Some(Tok::Punct(':'))) {
                        self.bump();
                        self.skip_field_type();
                        continue;
                    }
                }
            }
            if matches!(
                self.stack.last().map(|f| &f.kind),
                Some(FrameKind::StructTuple { .. })
            ) {
                // private tuple field type
                if !self.at_punct(')') {
                    self.skip_field_type();
                    self.bump_tuple_field_index();
                    continue;
                }
            }
            self.bump();
        }
    }

    fn skip_private_item_head(&mut self) {
        // Consume until we can skip body/semi, without recording.
        if self.at_ident("mod") {
            self.scan_mod(None);
            return;
        }
        if self.at_ident("impl") {
            self.scan_impl();
            return;
        }
        if self.at_ident("struct") {
            self.scan_struct(None);
            return;
        }
        if self.at_ident("enum") {
            self.scan_enum(None);
            return;
        }
        if self.at_ident("union") {
            self.scan_union(None);
            return;
        }
        if self.at_ident("trait") {
            self.scan_trait(None);
            return;
        }
        if self.at_ident("extern") {
            self.scan_extern(None);
            return;
        }
        if self.at_ident("fn") {
            self.bump();
            let _ = self.expect_ident_name();
            self.skip_after_fn_sig();
            return;
        }
        if self.at_ident("macro_rules") {
            self.bump();
            if self.at_punct('!') {
                self.bump();
            }
            let _ = self.expect_ident_name();
            if self.at_punct('{') {
                self.skip_balanced('{', '}');
            }
            return;
        }
        // const/static/type/use/macro: to semi or brace body
        self.bump();
        self.skip_until_semi_or_brace();
    }

    fn skip_after_fn_sig(&mut self) {
        // Skip generics, params, where, then body or ;
        while self.i < self.toks.len() {
            if self.at_punct(';') {
                self.bump();
                return;
            }
            if self.at_punct('{') {
                self.skip_balanced('{', '}');
                return;
            }
            if self.at_punct('(') {
                self.skip_balanced('(', ')');
                continue;
            }
            if self.at_punct('<') {
                self.skip_balanced('<', '>');
                continue;
            }
            if self.at_punct('[') {
                self.skip_balanced('[', ']');
                continue;
            }
            self.bump();
        }
    }

    fn skip_until_semi_or_brace(&mut self) {
        while self.i < self.toks.len() {
            if self.at_punct(';') {
                self.bump();
                return;
            }
            if self.at_punct('{') {
                self.skip_balanced('{', '}');
                return;
            }
            if self.at_punct('(') {
                self.skip_balanced('(', ')');
                continue;
            }
            if self.at_punct('<') {
                self.skip_balanced('<', '>');
                continue;
            }
            if self.at_punct('[') {
                self.skip_balanced('[', ']');
                continue;
            }
            self.bump();
        }
    }

    fn skip_balanced(&mut self, open: char, close: char) {
        if !self.at_punct(open) {
            return;
        }
        self.bump();
        let mut depth = 1i32;
        while self.i < self.toks.len() && depth > 0 {
            if self.at_punct(open) {
                depth += 1;
                self.bump();
            } else if self.at_punct(close) {
                depth -= 1;
                self.bump();
            } else if open != '<' && self.at_punct('<') {
                // nested angles only when scanning angles
                self.bump();
            } else {
                self.bump();
            }
        }
    }

    fn expect_ident_name(&mut self) -> Option<String> {
        // r#ident raw idents arrive as Ident("r") ... not fully handled; plain idents only.
        if let Some(Tok::Ident(s)) = self.cur() {
            // Skip keyword `r` raw ident: r # name — rare
            let name = s.clone();
            self.bump();
            Some(name)
        } else {
            None
        }
    }

    fn scan_use_name(&mut self) -> String {
        // Collect a readable form of the use tree head / alias
        let mut parts: Vec<String> = Vec::new();
        let mut last_ident: Option<String> = None;
        let mut depth = 0i32;
        let start = self.i;
        while self.i < self.toks.len() {
            if self.at_punct(';') && depth == 0 {
                break;
            }
            match self.cur() {
                Some(Tok::Punct('{')) => {
                    depth += 1;
                    parts.push("{".into());
                    self.bump();
                }
                Some(Tok::Punct('}')) => {
                    depth -= 1;
                    parts.push("}".into());
                    self.bump();
                }
                Some(Tok::Ident(s)) => {
                    last_ident = Some(s.clone());
                    parts.push(s.clone());
                    self.bump();
                }
                Some(Tok::Punct(c)) => {
                    parts.push(c.to_string());
                    self.bump();
                }
                Some(Tok::Lifetime(s)) => {
                    parts.push(format!("'{s}"));
                    self.bump();
                }
                None => break,
            }
            // safety: don't scan forever
            if self.i - start > 10_000 {
                break;
            }
        }
        // Prefer `as Alias` if present
        if let Some(as_pos) = parts.iter().position(|p| p == "as") {
            if let Some(alias) = parts.get(as_pos + 1) {
                return alias.clone();
            }
        }
        last_ident.unwrap_or_else(|| parts.join(""))
    }

    fn in_impl(&self) -> bool {
        self.stack
            .iter()
            .any(|f| matches!(f.kind, FrameKind::Impl { .. }))
    }

    fn in_trait(&self) -> bool {
        self.stack
            .iter()
            .any(|f| matches!(f.kind, FrameKind::Trait))
    }

    fn impl_self_name(&self) -> Option<String> {
        self.stack.iter().rev().find_map(|f| match &f.kind {
            FrameKind::Impl { self_name } => Some(self_name.clone()),
            _ => None,
        })
    }
}

fn first_type_name(toks: &[Tok]) -> Option<String> {
    // Grab last path segment before generics: foo::Bar<T> → Bar, &mut Baz → Baz
    let mut last: Option<String> = None;
    let mut i = 0;
    while i < toks.len() {
        match &toks[i] {
            Tok::Ident(s)
                if s == "mut" || s == "const" || s == "dyn" || s == "impl" || s == "for" =>
            {
                i += 1;
            }
            Tok::Ident(s) => {
                last = Some(s.clone());
                i += 1;
            }
            Tok::Punct('&') | Tok::Punct('*') | Tok::Punct('!') => i += 1,
            Tok::Punct(':') => {
                // :: path
                i += 1;
            }
            Tok::Punct('<') => {
                // skip generics
                let mut d = 1;
                i += 1;
                while i < toks.len() && d > 0 {
                    match &toks[i] {
                        Tok::Punct('<') => d += 1,
                        Tok::Punct('>') => d -= 1,
                        _ => {}
                    }
                    i += 1;
                }
            }
            Tok::Lifetime(_) => i += 1,
            _ => i += 1,
        }
    }
    last
}

fn normalize_vis_inner(parts: &[String]) -> String {
    if parts.is_empty() {
        return String::new();
    }
    // Common cases: crate, super, self, in path
    if parts.len() == 1 {
        return parts[0].clone();
    }
    if parts[0] == "in" {
        let mut out = String::from("in ");
        let mut i = 1;
        while i < parts.len() {
            out.push_str(&parts[i]);
            i += 1;
        }
        // Insert :: between idents if missing — parts already include punct
        // Rebuild more carefully
        let mut rebuilt = String::from("in ");
        let mut first = true;
        let mut i = 1;
        while i < parts.len() {
            let p = &parts[i];
            if p == "::" || p == "{" || p == "}" || p == "," || p == "(" || p == ")" {
                rebuilt.push_str(p);
                first = p == "::";
            } else if p.chars().all(|c| c.is_ascii_alphanumeric() || c == '_') {
                if !first
                    && !rebuilt.ends_with("::")
                    && !rebuilt.ends_with(' ')
                    && !rebuilt.ends_with('{')
                    && !rebuilt.ends_with(',')
                {
                    // adjacent idents — shouldn't happen
                }
                if !first && rebuilt.ends_with(|c: char| c.is_ascii_alphanumeric() || c == '_') {
                    rebuilt.push_str("::");
                }
                rebuilt.push_str(p);
                first = false;
            } else {
                rebuilt.push_str(p);
                first = false;
            }
            i += 1;
        }
        return rebuilt;
    }
    parts.join("")
}

/// Map a path relative to `src/` onto the default semantic module path.
fn module_path_for_rel(rel: &str) -> String {
    let rel = rel.replace('\\', "/");
    if rel == "lib.rs" || rel == "main.rs" {
        return "crate".into();
    }
    let without_ext = rel.strip_suffix(".rs").unwrap_or(&rel);
    let segments: Vec<&str> = without_ext.split('/').collect();
    let mut parts: Vec<&str> = vec!["crate"];
    match segments.as_slice() {
        [mod_rs] if *mod_rs != "mod" => {
            parts.push(mod_rs);
        }
        [dirs @ .., "mod"] => {
            parts.extend_from_slice(dirs);
        }
        segs => {
            parts.extend_from_slice(segs);
        }
    }
    parts.join("::")
}

fn inventory_visibility_for_tree(src_root: &Path) -> Result<Vec<String>, String> {
    let walk = walk_src_tree(src_root);
    if !walk.failures.is_empty() {
        return Err(format!(
            "traversal/read failures:\n{}",
            format_walk_failures(&walk.failures)
        ));
    }
    if walk.files.is_empty() {
        return Err(format!(
            "zero .rs files discovered under {} (expected at least one for visibility inventory)",
            rel_display(src_root)
        ));
    }

    let mut all: Vec<String> = Vec::new();
    let mut errors: Vec<String> = Vec::new();

    for file in &walk.files {
        let text = match std::str::from_utf8(&file.bytes) {
            Ok(s) => s,
            Err(_) => {
                errors.push(format!("invalid UTF-8: {}", file.rel));
                continue;
            }
        };
        let mut lx = Lexer::new(text);
        let toks = match lx.tokenize() {
            Ok(t) => t,
            Err(e) => {
                errors.push(format!("{}: tokenize error: {e}", file.rel));
                continue;
            }
        };
        let file_path = format!("src/{}", file.rel.replace('\\', "/"));
        let module = module_path_for_rel(&file.rel);
        match VisScanner::run(file_path, &module, &toks) {
            Ok(mut recs) => all.append(&mut recs),
            Err(errs) => errors.extend(errs),
        }
    }

    if !errors.is_empty() {
        errors.sort();
        return Err(format!("visibility scan failures:\n{}", errors.join("\n")));
    }

    all.sort();
    all.dedup();
    Ok(all)
}

fn compare_record_sets(actual: &[String], allowed: &[String]) -> Result<(), String> {
    let actual_set: BTreeSet<&str> = actual.iter().map(String::as_str).collect();
    let allowed_set: BTreeSet<&str> = allowed.iter().map(String::as_str).collect();

    let missing: Vec<&str> = allowed_set.difference(&actual_set).copied().collect();
    let unexpected: Vec<&str> = actual_set.difference(&allowed_set).copied().collect();

    if missing.is_empty() && unexpected.is_empty() {
        return Ok(());
    }

    let mut msg = String::from("visibility inventory does not match allowlist:\n");
    if !missing.is_empty() {
        msg.push_str("missing (in allowlist, not in source):\n");
        for r in missing {
            msg.push_str("  ");
            msg.push_str(r);
            msg.push('\n');
        }
    }
    if !unexpected.is_empty() {
        msg.push_str("unexpected (in source, not in allowlist):\n");
        for r in unexpected {
            msg.push_str("  ");
            msg.push_str(r);
            msg.push('\n');
        }
    }
    Err(msg)
}

fn load_allowlist() -> Result<Vec<String>, String> {
    let path = manifest_dir().join(ALLOWLIST_REL);
    let text = fs::read_to_string(&path).map_err(|e| {
        format!(
            "failed to read visibility allowlist {}: {e}\n\
             Generate with: cargo test --test source_layout dump_visibility_inventory -- --ignored --nocapture",
            rel_display(&path)
        )
    })?;
    let mut records = Vec::new();
    for (lineno, line) in text.lines().enumerate() {
        let line = line.trim();
        if line.is_empty() || line.starts_with('#') {
            continue;
        }
        if line.matches('|').count() != 4 {
            return Err(format!(
                "{}:{}: allowlist record must have 5 `|`-separated fields: {line}",
                rel_display(&path),
                lineno + 1
            ));
        }
        records.push(line.to_string());
    }
    records.sort();
    records.dedup();
    Ok(records)
}

// ─────────────────────────── fixture writers ───────────────────────────

fn write_src_file(src_root: &Path, rel: &str, contents: &str) {
    let path = src_root.join(rel);
    if let Some(parent) = path.parent() {
        fs::create_dir_all(parent).unwrap_or_else(|e| {
            panic!("mkdir {}: {e}", parent.display());
        });
    }
    fs::write(&path, contents).unwrap_or_else(|e| {
        panic!("write {}: {e}", path.display());
    });
}

fn n_lines_lf(n: usize) -> String {
    // n LF-terminated lines (exactly n physical lines).
    let mut s = String::with_capacity(n * 2);
    for _ in 0..n {
        s.push('a');
        s.push('\n');
    }
    s
}

fn n_lines_no_final_lf(n: usize) -> String {
    assert!(n >= 1);
    let mut s = String::new();
    for i in 0..n {
        s.push('b');
        if i + 1 < n {
            s.push('\n');
        }
    }
    s
}

// ─────────────────────────── production tests ───────────────────────────

#[test]
fn production_rust_sources_do_not_exceed_physical_line_limit() {
    let src = production_src_root();
    if let Err(e) = assert_line_limits_ok(&src) {
        panic!("{e}");
    }
}

#[test]
fn production_rust_source_inventory_matches_owned_modules() {
    // Unit control: unexpected scratch path is rejected with its name.
    {
        let root = temp_workspace("inventory_test_vis");
        let src = root.join("src");
        fs::create_dir_all(&src).unwrap();
        // 17-line otherwise valid-looking file that must not pass inventory.
        let mut body = String::new();
        for i in 1..=17 {
            body.push_str(&format!("// line {i}\n"));
        }
        write_src_file(&src, "test_vis.rs", &body);
        write_src_file(&src, "lib.rs", "fn main() {}\n");
        let err = assert_owned_inventory(&src).expect_err("unowned test_vis.rs must be rejected");
        assert!(
            err.contains("test_vis.rs"),
            "failure must name unexpected path test_vis.rs, got:\n{err}"
        );
        assert!(
            err.contains("unexpected"),
            "failure must report unexpected inventory entries, got:\n{err}"
        );
    }

    let src = production_src_root();
    if let Err(e) = assert_owned_inventory(&src) {
        panic!("{e}");
    }
    if let Err(e) = assert_symbol_owners(&src) {
        panic!("{e}");
    }
}

#[test]
fn production_rust_visibility_matches_exact_ceiling() {
    let src = production_src_root();
    let actual = inventory_visibility_for_tree(&src).unwrap_or_else(|e| panic!("{e}"));
    let allowed = load_allowlist().unwrap_or_else(|e| panic!("{e}"));
    if allowed.is_empty() {
        panic!(
            "visibility allowlist at {ALLOWLIST_REL} has no records.\n\
             After reorganization, generate the inventory with:\n\
               cargo test --test source_layout dump_visibility_inventory -- --ignored --nocapture\n\
             Review and install the dump into {ALLOWLIST_REL}.\n\
             Current actual inventory ({} records):\n{}",
            actual.len(),
            actual.join("\n")
        );
    }
    if let Err(e) = compare_record_sets(&actual, &allowed) {
        panic!("{e}");
    }
}

/// Ignored helper: print the full visibility inventory for allowlist generation.
#[test]
#[ignore]
fn dump_visibility_inventory() {
    let src = production_src_root();
    let actual = inventory_visibility_for_tree(&src).unwrap_or_else(|e| panic!("{e}"));
    eprintln!("# {} visibility records", actual.len());
    for r in &actual {
        println!("{r}");
    }
}

// ─────────────────────────── physical-line unit controls ───────────────────────────

#[test]
fn line_limit_accepts_exactly_5000_lf_terminated_lines() {
    let root = temp_workspace("limit_5000_ok");
    let src = root.join("src");
    write_src_file(&src, "lib.rs", &n_lines_lf(PHYSICAL_LINE_LIMIT));
    assert_line_limits_ok(&src).expect("5000 LF-terminated lines must pass");
}

#[test]
fn line_limit_rejects_5001_lf_terminated_lines() {
    let root = temp_workspace("limit_5001_fail");
    let src = root.join("src");
    write_src_file(&src, "lib.rs", &n_lines_lf(PHYSICAL_LINE_LIMIT + 1));
    let err = assert_line_limits_ok(&src).expect_err("5001 lines must fail");
    assert!(
        err.contains(&format!(
            "lib.rs: {} physical lines (limit {PHYSICAL_LINE_LIMIT})",
            PHYSICAL_LINE_LIMIT + 1
        )),
        "must report offender with path and counts, got:\n{err}"
    );
}

#[test]
fn line_limit_counts_5000_lines_without_final_lf() {
    let root = temp_workspace("limit_5000_no_lf");
    let src = root.join("src");
    let body = n_lines_no_final_lf(PHYSICAL_LINE_LIMIT);
    assert_eq!(physical_lines(body.as_bytes()), PHYSICAL_LINE_LIMIT);
    write_src_file(&src, "lib.rs", &body);
    assert_line_limits_ok(&src).expect("5000 lines without final LF still count as 5000 and pass");
}

#[test]
fn line_limit_finds_nested_offender() {
    let root = temp_workspace("limit_nested");
    let src = root.join("src");
    write_src_file(&src, "lib.rs", "fn main() {}\n");
    write_src_file(
        &src,
        "deep/nested/mod.rs",
        &n_lines_lf(PHYSICAL_LINE_LIMIT + 3),
    );
    let err = assert_line_limits_ok(&src).expect_err("nested offender must fail");
    assert!(
        err.contains("deep/nested/mod.rs"),
        "must name nested path, got:\n{err}"
    );
    assert!(
        err.contains(&format!(
            "deep/nested/mod.rs: {} physical lines (limit {PHYSICAL_LINE_LIMIT})",
            PHYSICAL_LINE_LIMIT + 3
        )),
        "must report exact offender line, got:\n{err}"
    );
}

#[test]
fn line_limit_rejects_symlink_under_src() {
    let root = temp_workspace("limit_symlink");
    let src = root.join("src");
    fs::create_dir_all(&src).unwrap();
    write_src_file(&src, "lib.rs", "fn main() {}\n");
    let target = src.join("lib.rs");
    let link = src.join("alias.rs");
    // aarch64-apple-darwin: std::os::unix is the macOS API surface.
    std::os::unix::fs::symlink(&target, &link).unwrap_or_else(|e| {
        panic!("symlink failed: {e}");
    });
    let err = assert_line_limits_ok(&src).expect_err("symlink must not be ignored");
    assert!(
        err.contains("symlink") && err.contains(&rel_display(&link)),
        "must report symlink with path, got:\n{err}"
    );
}

#[test]
fn line_limit_empty_tree_reports_root_and_zero_rs() {
    let root = temp_workspace("limit_empty");
    let src = root.join("src");
    fs::create_dir_all(&src).unwrap();
    let err = assert_line_limits_ok(&src).expect_err("empty tree must fail");
    assert!(
        err.contains(&rel_display(&src)) || err.contains("zero .rs"),
        "must mention root path or zero discovery, got:\n{err}"
    );
    assert!(
        err.contains("zero .rs files discovered"),
        "must report zero discovered .rs, got:\n{err}"
    );
}

#[test]
fn line_limit_invalid_utf8_reports_path_independently() {
    let root = temp_workspace("limit_utf8");
    let src = root.join("src");
    fs::create_dir_all(&src).unwrap();
    // Valid short file + invalid UTF-8 named .rs (also short on lines).
    write_src_file(&src, "lib.rs", "fn main() {}\n");
    let bad = src.join("bad.rs");
    fs::write(&bad, [b'f', b'n', b' ', 0xFF, b'\n']).unwrap();
    let err = assert_line_limits_ok(&src).expect_err("invalid UTF-8 must fail");
    assert!(
        err.contains("bad.rs"),
        "must name the invalid UTF-8 file, got:\n{err}"
    );
    assert!(
        err.contains("invalid UTF-8"),
        "must classify as UTF-8 failure, got:\n{err}"
    );
}

#[test]
fn line_limit_rejects_unix_domain_socket() {
    // Darwin SUN_PATH is short; keep the bind path under /tmp rather than the
    // long CARGO_TARGET_TMPDIR tree used by other controls.
    let root = PathBuf::from(format!(
        "/tmp/uno-sl-sock-{}-{}",
        std::process::id(),
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|d| d.as_nanos())
            .unwrap_or(0)
    ));
    let _ = fs::remove_dir_all(&root);
    fs::create_dir_all(&root).unwrap();
    let src = root.join("src");
    fs::create_dir_all(&src).unwrap();
    write_src_file(&src, "lib.rs", "fn main() {}\n");
    let sock_path = src.join("s.rs");

    // aarch64-apple-darwin: UnixListener is the macOS API surface.
    let _listener = std::os::unix::net::UnixListener::bind(&sock_path).unwrap_or_else(|e| {
        panic!("bind unix socket {}: {e}", sock_path.display());
    });
    // Ensure the walker sees a non-file, non-dir, non-symlink entry.
    let err = assert_line_limits_ok(&src).expect_err("unix socket must be rejected");
    assert!(
        err.contains("unknown file type") && err.contains(&rel_display(&sock_path)),
        "must reject socket as unknown file type with path, got:\n{err}"
    );
    drop(_listener);
    let _ = fs::remove_dir_all(&root);
}

#[test]
fn line_limit_rejects_unreadable_regular_file() {
    // M3-plan §5: real regular-file read failure with path-bearing evidence.
    use std::os::unix::fs::PermissionsExt;

    let root = temp_workspace("limit_read_fail");
    let src = root.join("src");
    write_src_file(&src, "lib.rs", "fn main() {}\n");
    let blocked = src.join("blocked.rs");
    fs::write(&blocked, "fn blocked() {}\n").unwrap_or_else(|e| {
        panic!("write blocked.rs: {e}");
    });
    let mut perms = fs::metadata(&blocked)
        .unwrap_or_else(|e| panic!("metadata blocked.rs: {e}"))
        .permissions();
    perms.set_mode(0o000);
    fs::set_permissions(&blocked, perms).unwrap_or_else(|e| {
        panic!("chmod blocked.rs: {e}");
    });

    let err = assert_line_limits_ok(&src).expect_err("unreadable regular file must fail");

    // Restore permissions so the temp tree can be cleaned up.
    let mut restore = fs::metadata(&blocked)
        .unwrap_or_else(|e| panic!("metadata for restore: {e}"))
        .permissions();
    restore.set_mode(0o644);
    let _ = fs::set_permissions(&blocked, restore);

    assert!(
        err.contains("blocked.rs"),
        "must name blocked.rs, got:\n{err}"
    );
    assert!(
        err.contains("read failed"),
        "must classify as read-failure, got:\n{err}"
    );
}

// ─────────────────────────── visibility unit controls ───────────────────────────

fn assert_rejects_record(src_body_files: &[(&str, &str)], unexpected_record: &str) {
    let root = temp_workspace(&format!(
        "vis_{}",
        unexpected_record
            .chars()
            .map(|c| if c.is_ascii_alphanumeric() { c } else { '_' })
            .take(40)
            .collect::<String>()
    ));
    let src = root.join("src");
    for (rel, body) in src_body_files {
        write_src_file(&src, rel, body);
    }
    let actual = inventory_visibility_for_tree(&src).unwrap_or_else(|e| panic!("{e}"));
    // Empty allowlist → every actual record is unexpected
    let err = compare_record_sets(&actual, &[])
        .expect_err("non-empty unauthorized inventory must fail allowlist compare");
    // Exact allowlist-failure framing from compare_record_sets (M3-plan §5).
    assert!(
        err.starts_with("visibility inventory does not match allowlist:\n"),
        "failure must start with allowlist mismatch header, got:\n{err}"
    );
    assert!(
        err.contains("unexpected (in source, not in allowlist):\n"),
        "failure must report unexpected records with exact label, got:\n{err}"
    );
    // Full five-field record must appear as its own indented entry (not a suffix match).
    let unexpected_line = format!("  {unexpected_record}");
    assert!(
        err.lines().any(|l| l == unexpected_line.as_str()),
        "failure must list exact normalized record `{unexpected_record}` on its own line, actual={actual:?}\nerr:\n{err}"
    );
}

#[test]
fn visibility_rejects_pub_crate_function() {
    assert_rejects_record(
        &[("lib.rs", "pub(crate) fn crate_visible() {}\n")],
        "src/lib.rs|crate|pub(crate)|function|crate_visible",
    );
}

#[test]
fn visibility_rejects_pub_self_function() {
    assert_rejects_record(
        &[("lib.rs", "pub(self) fn self_visible() {}\n")],
        "src/lib.rs|crate|pub(self)|function|self_visible",
    );
}

#[test]
fn visibility_rejects_pub_in_crate_function() {
    assert_rejects_record(
        &[("lib.rs", "pub(in crate) fn in_crate_visible() {}\n")],
        "src/lib.rs|crate|pub(in crate)|function|in_crate_visible",
    );
}

#[test]
fn visibility_rejects_pub_in_path_function() {
    // Restricted path form distinct from bare `pub(in crate)`.
    assert_rejects_record(
        &[
            ("lib.rs", "mod nested;\n"),
            ("nested.rs", "pub(in crate::nested) fn path_visible() {}\n"),
        ],
        "src/nested.rs|crate::nested|pub(in crate::nested)|function|path_visible",
    );
}

#[test]
fn visibility_rejects_pub_super_field() {
    assert_rejects_record(
        &[(
            "lib.rs",
            "pub struct Host {\n    pub(super) field: i32,\n}\n",
        )],
        "src/lib.rs|crate|pub(super)|field|Host::field",
    );
}

#[test]
fn visibility_rejects_pub_super_type() {
    assert_rejects_record(
        &[("lib.rs", "pub(super) type Alias = i32;\n")],
        "src/lib.rs|crate|pub(super)|type|Alias",
    );
}

#[test]
fn visibility_rejects_pub_super_const() {
    assert_rejects_record(
        &[("lib.rs", "pub(super) const VALUE: i32 = 1;\n")],
        "src/lib.rs|crate|pub(super)|const|VALUE",
    );
}

#[test]
fn visibility_rejects_pub_super_enum() {
    assert_rejects_record(
        &[("lib.rs", "pub(super) enum Kind { A, B }\n")],
        "src/lib.rs|crate|pub(super)|enum|Kind",
    );
}

#[test]
fn visibility_rejects_pub_super_use() {
    assert_rejects_record(
        &[("lib.rs", "pub(super) use std::io;\n")],
        "src/lib.rs|crate|pub(super)|use|io",
    );
}

#[test]
fn visibility_rejects_pub_super_module() {
    assert_rejects_record(
        &[("lib.rs", "pub(super) mod inner {\n    fn f() {}\n}\n")],
        "src/lib.rs|crate|pub(super)|module|inner",
    );
}

#[test]
fn visibility_rejects_pub_super_tuple_field() {
    assert_rejects_record(
        &[("lib.rs", "pub struct Wrap(pub(super) i32);\n")],
        "src/lib.rs|crate|pub(super)|tuple_field|Wrap::0",
    );
}

#[test]
fn visibility_rejects_multiline_pub_super() {
    assert_rejects_record(
        &[("lib.rs", "pub(super)\nfn multi_line_item() {}\n")],
        "src/lib.rs|crate|pub(super)|function|multi_line_item",
    );
}

#[test]
fn visibility_rejects_inline_public_field_in_existing_module() {
    // Uses pre-existing `src/cli.rs` / `crate::cli` identity (M3-plan §5).
    // Public field after another token on the same line.
    assert_rejects_record(
        &[
            ("lib.rs", "pub mod cli;\n"),
            (
                "cli.rs",
                "pub struct State { ready: bool, pub flag: bool }\n",
            ),
        ],
        "src/cli.rs|crate::cli|pub|field|State::flag",
    );
}

#[test]
fn visibility_rejects_multiline_public_item_in_existing_module() {
    assert_rejects_record(
        &[
            ("lib.rs", "pub mod cli;\n"),
            ("cli.rs", "pub\nfn split_across_lines() {}\n"),
        ],
        "src/cli.rs|crate::cli|pub|function|split_across_lines",
    );
}

#[test]
fn visibility_accepts_exact_authorized_printer_moves() {
    let root = temp_workspace("vis_authorized_printer");
    let src = root.join("src");

    // Minimal tree that yields exactly the 15 authorized extraction records.
    // Modules are private so path-based semantic module paths still resolve
    // while no extra `pub mod` records appear.
    write_src_file(&src, "lib.rs", "mod fmt;\n");
    write_src_file(&src, "fmt.rs", "mod printer;\n");
    write_src_file(
        &src,
        "fmt/printer.rs",
        r#"
mod syntax;

pub(super) struct Printer;

impl Printer {
    pub(super) fn new_measure() {}
    pub(super) fn new_emit() {}
    pub(super) fn measured_len() {}
    pub(super) fn emit_module() {}
    pub(super) fn finish() {}
}
"#,
    );
    write_src_file(
        &src,
        "fmt/printer/syntax.rs",
        r#"
mod measure;

impl super::Printer {
    pub(super) fn emit_decl() {}
    pub(super) fn emit_import() {}
}
"#,
    );
    write_src_file(
        &src,
        "fmt/printer/syntax/measure.rs",
        r#"
pub(super) fn max_physical_segment_width() {}

impl crate::fmt::printer::Printer {
    pub(super) fn advance_col_for_flat_expr() {}
    pub(super) fn measure_flat_bar_match() {}
    pub(super) fn measure_flat_expr() {}
    pub(super) fn measure_flat_match_arm() {}
    pub(super) fn measure_flat_pattern() {}
    pub(super) fn measure_flat_single_ctor_inline() {}
    pub(super) fn measure_flat_type() {}
    pub(super) fn pipeline_flat_exceeds_budget() {}
}
"#,
    );

    let actual = inventory_visibility_for_tree(&src).unwrap_or_else(|e| panic!("{e}"));
    let allowed: Vec<String> = AUTHORIZED_PRINTER_MOVES
        .iter()
        .map(|s| (*s).to_string())
        .collect();

    // Also ensure we don't pick up private `mod` declarations etc.
    // Filter: only compare against authorized set — exact equality required.
    if let Err(e) = compare_record_sets(&actual, &allowed) {
        panic!(
            "authorized printer moves fixture must match exactly:\n{e}\nactual:\n{}",
            actual.join("\n")
        );
    }
}
