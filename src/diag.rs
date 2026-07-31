//! Diagnostics: typed error codes, byte-offset spans, and the §15-style
//! renderer (error[CODE], source line, caret underline, help line).
//!
//! Rendering rules (PLAN.md, M1):
//! - Caret columns count **characters** from the line start — byte offsets are
//!   for spans only, never for visual alignment.
//! - Tabs in the prefix are echoed as tabs in the caret padding, so the caret
//!   aligns at any tab width.
//! - A span whose start and end fall on different lines is rendered clamped to
//!   its start line: caret from the start column to end-of-line (no underflow).
//! - The echoed line is clamped to a fixed character window around the span
//!   (with `…` markers), and a span wider than the window is itself echoed as
//!   its first/last window of characters around a `…` cut marker, with the
//!   caret run capped to match — one rendered diagnostic is O(window), never
//!   O(line) or O(span), so a minified one-line file cannot blow up stderr
//!   (DECISIONS.md).
//! - Invisible characters (controls and the zero-width/bidi format characters
//!   named by the shared `is_invisible` predicate) in the echoed line are
//!   replaced one-for-one with U+FFFD: caret columns stay correct and neither
//!   a raw ESC nor a bidi override can pass through the echo. Tabs are the
//!   carve-out: raw in the prefix (the caret padding echoes them), one space
//!   at or after span start (so the caret width stays honest).
//! - All source slicing goes through char-boundary-safe helpers — a careless
//!   byte slice panics on non-char boundaries, a compiler crash on user input.

use std::num::NonZeroU64;

/// Identifies one source file within a run (index into the CLI's file list).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub struct FileId(pub u32);

/// A byte-offset range into one source file. Offsets always sit on char
/// boundaries when produced by the lexer; the renderer is defensive anyway.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Span {
    pub file: FileId,
    pub start: u32,
    pub end: u32,
}

/// Lexical diagnostic codes. The spec (§15) shows E0xxx codes for semantic
/// errors but is silent on lexical ones; this allocation is recorded in
/// DECISIONS.md. E0001 (unknown character) is named by PLAN.md.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Code {
    /// Unknown character — the catch-all rejection path.
    E0001,
    /// Unterminated string literal (raw newline or EOF inside `"…"`).
    E0002,
    /// Unknown or incomplete escape sequence.
    E0003,
    /// Malformed `\u{…}` escape (empty, unterminated, non-hex, out of range,
    /// surrogate).
    E0004,
    /// Int literal outside ±(2^53 − 1) (§3.1 — a compile error).
    E0005,
    /// Malformed numeric literal (underscore placement, `0x` with no digits,
    /// digit-run/identifier adjacency).
    E0006,
    /// Float literal that rounds to ±Infinity under f64 (§3.1: no Infinity
    /// literals).
    E0007,
    /// Block comment `/*` — Ono has no block comments (§2.1).
    E0008,
    /// Unterminated template literal (text or hole reaching EOF).
    E0009,
    /// Invalid identifier — `_` misuse (§2.2: casing is syntax; `_` is only
    /// the standalone wildcard and a digit separator).
    E0010,
    /// Unexpected token (generic expected/found; covers `else 5`, `()` bare,
    /// `_` in expression, keyword as binder, `match x { }` zero arms, missing
    /// extern return type, and "not yet implemented" stubs).
    E0011,
    /// Import after the first declaration (R-M2-1).
    E0012,
    /// Bare expression at module level (R-M2-1).
    E0013,
    /// Malformed type declaration (`Name()`, mixed named/unnamed ctor params,
    /// `|` after a non-reinterpretable RHS, `(Int)` with no `=>`).
    E0014,
    /// Invalid pipeline stage (§4.4; R-M2-6).
    E0015,
    /// `?` continued mid-expression without parens (R-M2-16).
    E0016,
    /// Record literal where a block is required (R-M2-9).
    E0017,
    /// Block must end with an expression (R-M2-10).
    E0018,
    /// Invalid pattern (Float literal, `-1`, `Ctor()`, rest not last).
    E0019,
    /// Malformed lambda (`x => …` needs parentheses; R-M2-8).
    E0020,
    /// Template tag error (non-adjacent or depth > 2; R-M2-12).
    E0021,
    /// `export` illegal on this declaration (extern/test; §11.1).
    E0022,
    /// Malformed import (named item must be Upper; alias must be lowercase).
    E0023,
    /// Nesting too deep (R-M2-18, limit 500).
    E0024,
    /// Keyword-form operand error (`panic`/`return`; R-M2-7/17).
    E0025,
    /// Module-qualified Upper reference `mod.Ctor` / `mod.Type`.
    E0026,
    /// Wrong spread form for context (`..` vs `...`).
    E0027,
    // ── M4 type-checker codes (DECISIONS.md R-M4-1) ──
    /// Unbound value, type, constructor, or module name.
    E0300,
    /// Field access on a non-record / undetermined receiver (§6.2 known-receiver).
    E0311,
    /// Type mismatch (expected vs found).
    E0401,
    /// Cannot unify two types.
    E0402,
    /// Function must not return a pure proposition (`Bool` / Bool-equation abstract) (R-NO-PROP).
    E0410,
    /// Nullary function without parameters (R-NO-NULLARY-FN): use `let` for values.
    E0411,
    /// `produce` / multi-op expression-block result rules (R-PRODUCE).
    E0412,
    /// Division or remainder by a proven-zero divisor (R-FLOW-REFINE).
    E0413,
    /// Unused named value binding (R-RELEVANT).
    E0414,
    /// Reserved (was pattern wildcard ban under old R-RELEVANT).
    E0415,
    /// `Result`/`AsyncResult` error type must not be a language scalar (R-RESULT-ERR).
    E0416,
    /// Duplicate value binding in the same scope (R-NO-REBIND).
    E0417,
    /// Cycle in the module import graph (§11.3).
    E0501,
    /// Imported module path not found.
    E0502,
    /// Import scheme not allowed for the current build target (e.g. `web:` on native).
    E0503,
    /// Unknown field on a record or single-constructor shape (§6.1).
    E0601,
    /// Single-constructor type with an unnamed payload (R-M2-35 / §3.3).
    E0631,
    /// Anonymous record in a rest position (§3.2 R1–R3).
    E0632,
    /// Type equation to another type banned — use an ADT holder or self-brand (R-NO-TYPE-EQ).
    E0633,
    /// Private shape field used outside its defining module (R-PRIVATE-FIELD).
    E0634,
    /// Wrong or unlabeled argument at a declared-function call (§5.1 E0711).
    E0711,
    /// Missing required label at a declared-function call (§5.1).
    E0712,
    /// Extra / unknown label at a declared-function call (§5.1).
    E0713,
    /// Duplicate label at a call site (§5.1).
    E0714,
    // ── M5 type-checker codes (DECISIONS.md R-M5-1) ──
    /// Non-exhaustive match (§4.5).
    E0801,
    /// Redundant match arm (§4.5).
    E0802,
    /// Identity match — every arm rebuilds the scrutinee unchanged (R-MATCH-IDENTITY).
    E0803,
    /// Single-arm match — no branching (R-MATCH-MULTI-ARM).
    E0804,
    /// Always-true or always-false condition (R-FLOW-DEAD).
    E0805,
    /// Match arm can never match: scrutinee is a known constant (R-FLOW-DEAD).
    E0806,
    /// Catch-all when only one constructor remains (R-MATCH-RESIDUAL).
    E0807,
    /// Incomparable type for `==` / `!=` (§10.1).
    E0810,
    /// Illegal Dict/Set key type (§10.2).
    E0811,
    /// Template hole has no `toString(of: T): String` in T's home module (§2.3).
    E0820,
    /// Exported `main` has an illegal shape (§8.5).
    E0830,
    /// `?` outside a Result-propagating context, or wrong Err type (§7.2).
    E0840,
    /// `return` type mismatch or `return` outside a function (§4.6).
    E0841,
}

impl Code {
    pub fn as_str(self) -> &'static str {
        match self {
            Code::E0001 => "E0001",
            Code::E0002 => "E0002",
            Code::E0003 => "E0003",
            Code::E0004 => "E0004",
            Code::E0005 => "E0005",
            Code::E0006 => "E0006",
            Code::E0007 => "E0007",
            Code::E0008 => "E0008",
            Code::E0009 => "E0009",
            Code::E0010 => "E0010",
            Code::E0011 => "E0011",
            Code::E0012 => "E0012",
            Code::E0013 => "E0013",
            Code::E0014 => "E0014",
            Code::E0015 => "E0015",
            Code::E0016 => "E0016",
            Code::E0017 => "E0017",
            Code::E0018 => "E0018",
            Code::E0019 => "E0019",
            Code::E0020 => "E0020",
            Code::E0021 => "E0021",
            Code::E0022 => "E0022",
            Code::E0023 => "E0023",
            Code::E0024 => "E0024",
            Code::E0025 => "E0025",
            Code::E0026 => "E0026",
            Code::E0027 => "E0027",
            Code::E0300 => "E0300",
            Code::E0311 => "E0311",
            Code::E0401 => "E0401",
            Code::E0402 => "E0402",
            Code::E0410 => "E0410",
            Code::E0411 => "E0411",
            Code::E0412 => "E0412",
            Code::E0413 => "E0413",
            Code::E0414 => "E0414",
            Code::E0415 => "E0415",
            Code::E0416 => "E0416",
            Code::E0417 => "E0417",
            Code::E0501 => "E0501",
            Code::E0502 => "E0502",
            Code::E0503 => "E0503",
            Code::E0601 => "E0601",
            Code::E0631 => "E0631",
            Code::E0632 => "E0632",
            Code::E0633 => "E0633",
            Code::E0634 => "E0634",
            Code::E0711 => "E0711",
            Code::E0712 => "E0712",
            Code::E0713 => "E0713",
            Code::E0714 => "E0714",
            Code::E0801 => "E0801",
            Code::E0802 => "E0802",
            Code::E0803 => "E0803",
            Code::E0804 => "E0804",
            Code::E0805 => "E0805",
            Code::E0806 => "E0806",
            Code::E0807 => "E0807",
            Code::E0810 => "E0810",
            Code::E0811 => "E0811",
            Code::E0820 => "E0820",
            Code::E0830 => "E0830",
            Code::E0840 => "E0840",
            Code::E0841 => "E0841",
        }
    }
}

/// One diagnostic. Hints are offered only when the suggested edit is right
/// (§15); errors are never silent (CLAUDE.md law 4).
#[derive(Debug, Clone, PartialEq)]
pub struct Diagnostic {
    pub code: Code,
    pub span: Span,
    pub message: String,
    pub hint: Option<String>,
}

/// Failure to construct a coherent [`SourceFile`].
#[derive(Debug)]
pub struct SourceFileError {
    cause: SourceFileErrorCause,
}

#[derive(Debug)]
enum SourceFileErrorCause {
    TooLarge { bytes: usize },
    LineIndexLengthOverflow { bytes: usize },
    LineIndexReservation(std::collections::TryReserveError),
}

impl std::fmt::Display for SourceFileError {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match &self.cause {
            SourceFileErrorCause::TooLarge { bytes } => write!(
                formatter,
                "source text is {bytes} bytes and exceeds the u32 span-offset limit"
            ),
            SourceFileErrorCause::LineIndexLengthOverflow { bytes } => write!(
                formatter,
                "source text is {bytes} bytes but its line-index length is not representable"
            ),
            SourceFileErrorCause::LineIndexReservation(error) => {
                write!(formatter, "cannot reserve the source line index: {error}")
            }
        }
    }
}

impl std::error::Error for SourceFileError {
    fn source(&self) -> Option<&(dyn std::error::Error + 'static)> {
        match &self.cause {
            SourceFileErrorCause::LineIndexReservation(error) => Some(error),
            SourceFileErrorCause::TooLarge { .. }
            | SourceFileErrorCause::LineIndexLengthOverflow { .. } => None,
        }
    }
}

/// Named construction boundary for [`SourceFile`]. Positional name/text cannot
/// be silently swapped (R-M3-13).
///
/// `name` is an [`OsString`] so diagnostic headers can preserve non-Unicode
/// path bytes under the single-OsStr rule on macOS (R-M3-11 / DECISIONS.md).
#[derive(Debug, Clone)]
pub struct SourceFileInput {
    pub id: FileId,
    pub name: std::ffi::OsString,
    pub text: String,
}

/// Invalid raw source offset (R-M3-13). Never silently rounds or clamps.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum SourcePositionError {
    BeyondEnd {
        offset: u32,
        source_len: u32,
    },
    NotUtf8Boundary {
        offset: u32,
    },
    /// Batch offsets must be non-decreasing (R-M3-13 / AGENTS.md).
    UnsortedOffset {
        previous: u32,
        offset: u32,
    },
}

/// A source-bound validated byte offset.
#[derive(Clone, Copy)]
pub(crate) struct SourcePosition<'a> {
    source: &'a SourceFile,
    offset: u32,
}

impl std::fmt::Debug for SourcePosition<'_> {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("SourcePosition")
            .field("offset", &self.offset)
            .finish_non_exhaustive()
    }
}

impl SourcePosition<'_> {
    #[allow(dead_code)] // R-M3-13 raw-coordinate API; exercised via position() in tests
    pub(crate) fn line(&self) -> NonZeroU64 {
        self.source.line_of_validated(self.offset)
    }

    #[allow(dead_code)] // R-M3-13 raw-coordinate API; exercised via position() in tests
    pub(crate) fn line_col(&self) -> (NonZeroU64, NonZeroU64) {
        self.source.line_col_validated(self.offset)
    }

    #[allow(dead_code)] // R-M3-13 raw-coordinate API
    pub(crate) fn offset(&self) -> u32 {
        self.offset
    }
}

/// One source file plus its coherent offset→line/column map.
///
/// The source fields are read-only after construction, so the text and its
/// derived line index cannot diverge.
///
/// ```compile_fail
/// use ono::diag::{FileId, SourceFile, SourceFileInput};
///
/// let mut file = SourceFile::new(SourceFileInput {
///     id: FileId(0),
///     name: "demo.ono".into(),
///     text: "let x = 1".into(),
/// })
/// .expect("small source");
/// file.text.push('\n');
/// ```
///
/// ```compile_fail
/// use ono::diag::{FileId, SourceFile};
/// // Old positional constructor is gone — name/text cannot be swapped.
/// let _ = SourceFile::new(FileId(0), "demo.ono".into(), "let x = 1".into());
/// ```
pub struct SourceFile {
    id: FileId,
    name: std::ffi::OsString,
    text: String,
    /// Byte offset of the start of each line (line 0 starts at 0).
    line_starts: Vec<u32>,
}

impl SourceFile {
    pub fn new(input: SourceFileInput) -> Result<Self, SourceFileError> {
        let SourceFileInput { id, name, text } = input;
        if text.len() > u32::MAX as usize {
            return Err(SourceFileError {
                cause: SourceFileErrorCause::TooLarge { bytes: text.len() },
            });
        }

        let line_index_len = text
            .bytes()
            .filter(|byte| *byte == b'\n')
            .count()
            .checked_add(1)
            .ok_or(SourceFileError {
                cause: SourceFileErrorCause::LineIndexLengthOverflow { bytes: text.len() },
            })?;
        let mut line_starts = Vec::new();
        line_starts
            .try_reserve_exact(line_index_len)
            .map_err(|error| SourceFileError {
                cause: SourceFileErrorCause::LineIndexReservation(error),
            })?;
        line_starts.push(0);
        for (i, b) in text.bytes().enumerate() {
            if b == b'\n' {
                line_starts.push(i as u32 + 1);
            }
        }
        Ok(SourceFile {
            id,
            name,
            text,
            line_starts,
        })
    }

    pub fn id(&self) -> FileId {
        self.id
    }

    /// Path/label as `OsStr` for the single-OsStr renderer (R-M3-11).
    pub fn name(&self) -> &std::ffi::OsStr {
        &self.name
    }

    pub fn text(&self) -> &str {
        &self.text
    }

    /// Validate a raw byte offset and bind it to this source (R-M3-13).
    #[allow(dead_code)] // R-M3-13 raw-coordinate API; negative tests in this module
    pub(crate) fn position(&self, offset: u32) -> Result<SourcePosition<'_>, SourcePositionError> {
        let len = self.text.len() as u32;
        if offset > len {
            return Err(SourcePositionError::BeyondEnd {
                offset,
                source_len: len,
            });
        }
        let off = offset as usize;
        if off < self.text.len() && !self.text.is_char_boundary(off) {
            return Err(SourcePositionError::NotUtf8Boundary { offset });
        }
        Ok(SourcePosition {
            source: self,
            offset,
        })
    }

    /// 1-based line number of a **validated** byte offset (crate-internal).
    /// Token/trivia offsets from the lexer are always valid. Public callers
    /// that receive raw offsets must use [`Self::position`] (R-M3-13) — no
    /// public API silently clamps or rounds.
    pub(crate) fn line_of(&self, offset: u32) -> NonZeroU64 {
        self.line_of_validated(offset)
    }

    /// 1-based (line, column) of a **validated** byte offset (crate-internal).
    /// The column counts Unicode scalars, not bytes.
    #[allow(dead_code)] // available for crate callers; warnings use SourcePosition
    pub(crate) fn line_col(&self, offset: u32) -> (NonZeroU64, NonZeroU64) {
        self.line_col_validated(offset)
    }

    fn line_of_validated(&self, offset: u32) -> NonZeroU64 {
        let line0 = match self.line_starts.binary_search(&offset) {
            Ok(i) => i,
            Err(i) => i.saturating_sub(1),
        };
        one_based_coordinate(line0 as u64)
    }

    fn line_col_validated(&self, offset: u32) -> (NonZeroU64, NonZeroU64) {
        let line = self.line_of_validated(offset);
        let ls = self.line_starts[(line.get() - 1) as usize] as usize;
        let column0 = safe_slice(&self.text, ls, offset as usize).chars().count();
        (line, one_based_coordinate(column0 as u64))
    }

    /// Resolve many source-ordered offsets to (line, column) in one monotone
    /// pass over `line_starts` and each physical line (R-M3-10). Offsets must
    /// be non-decreasing; a decreasing offset is a typed error (never silent
    /// wrong coordinates). Each is validated as a UTF-8 boundary ≤ source end.
    pub(crate) fn line_cols_sorted(
        &self,
        offsets: impl IntoIterator<Item = u32>,
    ) -> Result<Vec<(NonZeroU64, NonZeroU64)>, SourcePositionError> {
        let offsets: Vec<u32> = offsets.into_iter().collect();
        let mut out = Vec::with_capacity(offsets.len());
        if offsets.is_empty() {
            return Ok(out);
        }
        let source_len = self.text.len() as u32;
        // Monotone cursor into line_starts; never rescans earlier lines.
        let mut line_i = 0usize;
        // Cached scalar column walk within the current line.
        let mut col_line = 0usize;
        let mut col_byte = self.line_starts[0] as usize;
        let mut col_scalars = 0usize;
        let mut prev_offset: Option<u32> = None;

        for &offset in &offsets {
            if let Some(prev) = prev_offset {
                if offset < prev {
                    return Err(SourcePositionError::UnsortedOffset {
                        previous: prev,
                        offset,
                    });
                }
            }
            prev_offset = Some(offset);
            if offset > source_len {
                return Err(SourcePositionError::BeyondEnd { offset, source_len });
            }
            if offset as usize > self.text.len() || !self.text.is_char_boundary(offset as usize) {
                // End-of-source is a valid boundary even when empty.
                if offset as usize != self.text.len()
                    || !self.text.is_char_boundary(offset as usize)
                {
                    if (offset as usize) < self.text.len()
                        && !self.text.is_char_boundary(offset as usize)
                    {
                        return Err(SourcePositionError::NotUtf8Boundary { offset });
                    }
                }
            }
            // Advance line_i while the next line starts at/before offset.
            while line_i + 1 < self.line_starts.len() && self.line_starts[line_i + 1] <= offset {
                line_i += 1;
            }
            if line_i != col_line {
                col_line = line_i;
                col_byte = self.line_starts[line_i] as usize;
                col_scalars = 0;
            }
            let target = offset as usize;
            // Only walk forward within the line (monotone for sorted offsets).
            if target < col_byte {
                col_byte = self.line_starts[line_i] as usize;
                col_scalars = 0;
            }
            while col_byte < target {
                let ch = self.text[col_byte..]
                    .chars()
                    .next()
                    .ok_or(SourcePositionError::BeyondEnd { offset, source_len })?;
                col_byte += ch.len_utf8();
                col_scalars += 1;
            }
            if col_byte != target {
                // Landed past target without a char boundary hit — invalid.
                if !self.text.is_char_boundary(target) {
                    return Err(SourcePositionError::NotUtf8Boundary { offset });
                }
            }
            out.push((
                one_based_coordinate(line_i as u64),
                one_based_coordinate(col_scalars as u64),
            ));
        }
        Ok(out)
    }

    /// Private diagnostic path only — never available to formatter/warning
    /// callers (R-M3-13).
    fn diagnostic_position_clamped(&self, offset: u32) -> (NonZeroU64, NonZeroU64) {
        let offset = (offset as usize).min(self.text.len()) as u32;
        // Snap to a char boundary by walking forward (then back at EOF).
        let mut off = offset as usize;
        while off < self.text.len() && !self.text.is_char_boundary(off) {
            off += 1;
        }
        if off > self.text.len() {
            off = self.text.len();
        }
        while off > 0 && !self.text.is_char_boundary(off) {
            off -= 1;
        }
        self.line_col_validated(off as u32)
    }

    /// Byte bounds of a 0-based line, excluding its `\n`.
    fn line_bounds(&self, line0: usize) -> (usize, usize) {
        let start = self.line_starts[line0] as usize;
        let end = if line0 + 1 < self.line_starts.len() {
            self.line_starts[line0 + 1] as usize - 1
        } else {
            self.text.len()
        };
        (start, end)
    }

    /// Render one diagnostic as the §15-style block.
    pub fn render(&self, d: &Diagnostic) -> String {
        assert_eq!(
            d.span.file, self.id,
            "diagnostic rendered against the wrong file (compiler bug)"
        );
        // Private diagnostic path may clamp (R-M3-13).
        let (line, col) = self.diagnostic_position_clamped(d.span.start);
        let (ls, le) = self.line_bounds((line.get() - 1) as usize);
        let line_text = safe_slice(&self.text, ls, le);
        // Display CRLF files without the stray \r.
        let line_text = line_text.strip_suffix('\r').unwrap_or(line_text);
        let le = ls + line_text.len();

        let start = (d.span.start as usize).min(le);
        // Clamp multi-line spans to the start line: caret to end-of-line.
        let end = (d.span.end as usize).clamp(start, le);

        // Echo window: at most RENDER_CONTEXT_CHARS characters each side of
        // the span, with `…` markers where the line is cut.
        let ws = start
            - safe_slice(&self.text, ls, start)
                .chars()
                .rev()
                .take(RENDER_CONTEXT_CHARS)
                .map(char::len_utf8)
                .sum::<usize>();
        let we = end
            + safe_slice(&self.text, end, le)
                .chars()
                .take(RENDER_CONTEXT_CHARS)
                .map(char::len_utf8)
                .sum::<usize>();

        // The span itself is clamped too: wider than its own window, it is
        // echoed as its first and last RENDER_CONTEXT_CHARS characters around
        // a `…` cut marker, and the caret run shrinks to match the echoed
        // width — one rendered diagnostic is O(window), never O(span). In the
        // un-clamped case the caret stays character-exact.
        let span_text = safe_slice(&self.text, start, end);
        let span_chars = span_text.chars().count();
        let (span_echo, width) = if span_chars > 2 * RENDER_CONTEXT_CHARS + 1 {
            let head_end = start
                + span_text
                    .chars()
                    .take(RENDER_CONTEXT_CHARS)
                    .map(char::len_utf8)
                    .sum::<usize>();
            let tail_start = end
                - span_text
                    .chars()
                    .rev()
                    .take(RENDER_CONTEXT_CHARS)
                    .map(char::len_utf8)
                    .sum::<usize>();
            let echo = format!(
                "{}…{}",
                safe_slice(&self.text, start, head_end),
                safe_slice(&self.text, tail_start, end)
            );
            (echo, 2 * RENDER_CONTEXT_CHARS + 1)
        } else {
            (span_text.to_string(), span_chars.max(1))
        };

        // Invisible characters (controls plus the Cf-class troublemakers the
        // shared `is_invisible` predicate names) are replaced one-for-one
        // with U+FFFD: caret columns stay correct, and neither a raw ESC nor
        // a bidi override (Trojan source) can pass through the echo. Tabs
        // are the carve-out, split at span start: a tab in the PREFIX passes
        // through raw (the caret padding below echoes it, so alignment holds
        // at any tab width), while a tab AT or AFTER span start becomes one
        // space so the char-counted caret width stays honest.
        let sanitize_prefix = |c: char| {
            if c != '\t' && is_invisible(c) {
                '\u{FFFD}'
            } else {
                c
            }
        };
        let sanitize_span = |c: char| {
            if c == '\t' {
                ' '
            } else if is_invisible(c) {
                '\u{FFFD}'
            } else {
                c
            }
        };
        let mut echoed = String::new();
        if ws > ls {
            echoed.push('…');
        }
        echoed.extend(
            safe_slice(&self.text, ws, start)
                .chars()
                .map(sanitize_prefix),
        );
        echoed.extend(span_echo.chars().map(sanitize_span));
        echoed.extend(safe_slice(&self.text, end, we).chars().map(sanitize_span));
        if we < le {
            echoed.push('…');
        }

        // Padding echoes tabs so the caret aligns at any tab width; every
        // other prefix character (a leading `…` included) becomes one space
        // (columns are characters).
        let mut pad = String::new();
        if ws > ls {
            pad.push(' ');
        }
        pad.extend(
            safe_slice(&self.text, ws, start)
                .chars()
                .map(|c| if c == '\t' { '\t' } else { ' ' }),
        );

        // Path must go through the escaped OsStr renderer so LF/controls/
        // bidi/invalid-UTF-8 cannot inject terminal records (R-M3-11).
        let escaped_name = escape_os_str(&self.name);
        let mut out = String::new();
        out.push_str(&format!("error[{}]: {}\n", d.code.as_str(), d.message));
        out.push_str(&format!("  --> {escaped_name}:{line}:{col}\n"));
        out.push_str(&format!("   {echoed}\n"));
        out.push_str(&format!("   {pad}{}\n", "^".repeat(width)));
        if let Some(h) = &d.hint {
            out.push_str(&format!("   help: {h}\n"));
        }
        out
    }
}

/// One OsStr renderer for every dynamic path/flag/diagnostic record (R-M3-11).
///
/// macOS `OsStr` is byte-oriented; invalid UTF-8 path bytes remain covered.
pub fn escape_os_str(path: &std::ffi::OsStr) -> String {
    use std::os::unix::ffi::OsStrExt;
    let bytes = path.as_bytes();
    if let Ok(s) = std::str::from_utf8(bytes) {
        return escape_utf8_path(s);
    }
    let mut out = String::from("\"");
    let mut i = 0;
    while i < bytes.len() {
        match std::str::from_utf8(&bytes[i..]) {
            Ok(rest) => {
                push_escaped_path_chars(&mut out, rest);
                break;
            }
            Err(e) => {
                let valid_up = e.valid_up_to();
                if valid_up > 0 {
                    let s = std::str::from_utf8(&bytes[i..i + valid_up]).unwrap();
                    push_escaped_path_chars(&mut out, s);
                    i += valid_up;
                }
                let bad = e.error_len().unwrap_or(1);
                for b in &bytes[i..i + bad] {
                    out.push_str(&format!("\\x{b:02X}"));
                }
                i += bad;
            }
        }
    }
    out.push('"');
    out
}

fn escape_utf8_path(path: &str) -> String {
    if path
        .chars()
        .all(|c| c.is_ascii_alphanumeric() || matches!(c, '/' | '.' | '_' | '-' | ' '))
        && !path.contains('\\')
        && !path.contains('"')
        && !path.chars().any(|c| c.is_control() || is_invisible(c))
    {
        if path.contains(' ') {
            return format!("\"{path}\"");
        }
        return path.to_string();
    }
    let mut out = String::from("\"");
    push_escaped_path_chars(&mut out, path);
    out.push('"');
    out
}

fn push_escaped_path_chars(out: &mut String, s: &str) {
    for c in s.chars() {
        match c {
            '\\' => out.push_str("\\\\"),
            '"' => out.push_str("\\\""),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            c if c.is_control() || is_invisible(c) => {
                out.push_str(&format!("\\u{{{:X}}}", c as u32));
            }
            c => out.push(c),
        }
    }
}

fn one_based_coordinate(zero_based: u64) -> NonZeroU64 {
    // A source contains at most u32::MAX bytes, so both its zero-based line
    // index and character column are at most u32::MAX.
    NonZeroU64::new(zero_based + 1).expect("u32-bounded coordinate cannot wrap")
}

/// Characters of source echoed on each side of a rendered span (see the
/// module header; the choice is recorded in DECISIONS.md).
const RENDER_CONTEXT_CHARS: usize = 60;

/// Control characters plus default-ignorable / bidi / format scalars that
/// must never render raw on a terminal (R-M3-11).
///
/// The crate has no Unicode tables (zero-dependency ruling), so this is an
/// explicit, deterministic policy — not a full General_Category=Cf test.
/// Sanctioned set (every range is intentional; adjacent nonmembers must stay
/// visible):
///
/// | Range / scalar | Role |
/// |---|---|
/// | `char::is_control()` (Cc, incl. C0/C1) | controls |
/// | U+00AD | soft hyphen |
/// | U+034F | combining grapheme joiner |
/// | U+0600..=U+0605 | Arabic format (number signs, …) |
/// | U+061C | Arabic letter mark (bidi format) |
/// | U+06DD | Arabic end of ayah |
/// | U+070F | Syriac abbreviation mark (Cf) |
/// | U+08E2 | Arabic number sign above |
/// | U+115F, U+1160 | Hangul choseong/jungseong filler |
/// | U+17B4, U+17B5 | Khmer inherent vowels (Cf) |
/// | U+180B..=U+180F | Mongolian free variation selectors + MVS |
/// | U+200B..=U+200F | zero-widths, LRM/RLM |
/// | U+2028..=U+202F | line/para separators, bidi embeds/overrides, NNBSP |
/// | U+205F..=U+206F | MMSP through reserved Cf (isolates, word joiner, …) |
/// | U+3164 | Hangul filler |
/// | U+FE00..=U+FE0F | variation selectors |
/// | U+FEFF | zero-width no-break space (BOM) |
/// | U+FFA0 | halfwidth Hangul filler |
/// | U+FFF0..=U+FFF8 | reserved specials (default-ignorable) |
/// | U+110BD, U+110CD | Kaithi number signs |
/// | U+13430..=U+13438 | Egyptian hieroglyph format controls |
/// | U+1BCA0..=U+1BCA3 | shorthand format controls |
/// | U+1D173..=U+1D17A | musical format controls |
/// | U+E0000..=U+E0FFF | tags + variation selectors supplement |
///
/// The ONE predicate (law 6) shared by the path renderer, echo sanitizer,
/// lexer message paths (`char_display`, unknown-escape messages), and
/// managed-panic terminal escaping (R-M3-13).
pub fn is_invisible(c: char) -> bool {
    if c.is_control() {
        return true;
    }
    let u = c as u32;
    matches!(
        u,
        0x00AD // soft hyphen
        | 0x034F // combining grapheme joiner
        | 0x0600..=0x0605 // Arabic format (number signs, footnotes, …)
        | 0x061C // Arabic letter mark (bidi format)
        | 0x06DD // Arabic end of ayah
        | 0x070F // Syriac abbreviation mark (Cf; not Default_Ignorable)
        | 0x08E2 // Arabic number sign above
        | 0x115F | 0x1160 // Hangul choseong/jungseong filler
        | 0x17B4 | 0x17B5 // Khmer inherent vowels (Cf)
        | 0x180B..=0x180F // Mongolian free variation selectors + U+180E MVS
        | 0x200B..=0x200F // zero-widths, LRM/RLM
        | 0x2028..=0x202F // line/para separators, bidi embeds/overrides, NNBSP
        | 0x205F..=0x206F // MMSP through reserved Cf (isolates, word joiner, …)
        | 0x3164 // Hangul filler
        | 0xFE00..=0xFE0F // variation selectors
        | 0xFEFF // zero-width no-break space (BOM)
        | 0xFFA0 // halfwidth Hangul filler
        | 0xFFF0..=0xFFF8 // reserved specials (default-ignorable)
        | 0x110BD | 0x110CD // Kaithi number signs
        | 0x13430..=0x13438 // Egyptian hieroglyph format controls
        | 0x1BCA0..=0x1BCA3 // shorthand format controls
        | 0x1D173..=0x1D17A // musical format controls
        | 0xE0000..=0xE0FFF // tags + variation selectors supplement
    )
}

/// Terminal-safe escaping for managed panic / refusal text (R-M3-13).
/// Newline/tab get short forms; every other invisible/bidi character is a
/// visible `\u{…}` escape. Never emits raw members of [`is_invisible`].
pub fn escape_for_terminal(s: &str) -> String {
    let mut out = String::new();
    for c in s.chars() {
        match c {
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            c if is_invisible(c) => {
                out.push_str(&format!("\\u{{{:X}}}", c as u32));
            }
            c => out.push(c),
        }
    }
    out
}

/// Slice `text[a..b]`, clamping both ends onto char boundaries instead of
/// panicking (defense in depth; lexer spans are already boundary-aligned).
fn safe_slice(text: &str, a: usize, b: usize) -> &str {
    let n = text.len();
    let mut a = a.min(n);
    let mut b = b.min(n);
    while a < n && !text.is_char_boundary(a) {
        a += 1;
    }
    while b > 0 && !text.is_char_boundary(b) {
        b -= 1;
    }
    if b < a {
        b = a;
    }
    &text[a..b]
}

#[cfg(test)]
mod tests {
    use super::*;

    fn file(text: &str) -> SourceFile {
        SourceFile::new(SourceFileInput {
            id: FileId(0),
            name: "demo.ono".into(),
            text: text.into(),
        })
        .expect("small test source")
    }

    fn diag(span: (u32, u32), msg: &str) -> Diagnostic {
        Diagnostic {
            code: Code::E0001,
            span: Span {
                file: FileId(0),
                start: span.0,
                end: span.1,
            },
            message: msg.into(),
            hint: None,
        }
    }

    #[test]
    fn caret_columns_are_characters_not_bytes() {
        // "áá ;" — the two á are 2 bytes each; the `;` is at byte 5 but
        // character column 4, so the caret needs exactly 3 pad characters.
        let f = file("\u{e1}\u{e1} ;");
        let r = f.render(&diag((5, 6), "unknown character `;`"));
        let caret_line = r.lines().nth(3).unwrap();
        assert_eq!(caret_line, "      ^"); // 3-space indent + 3 char pads + caret
        assert!(r.contains("demo.ono:1:4"));
    }

    #[test]
    fn caret_padding_echoes_tabs() {
        let f = file("\tlet ;");
        let r = f.render(&diag((5, 6), "unknown character `;`"));
        let caret_line = r.lines().nth(3).unwrap();
        // indent, then a literal tab (echoed), then 4 spaces for "let ".
        assert_eq!(caret_line, "   \t    ^");
    }

    #[test]
    fn span_at_eof_renders_without_panic() {
        let f = file("let x");
        let r = f.render(&diag((5, 5), "unexpected end of file"));
        assert!(r.contains("let x"));
        assert!(r.lines().nth(3).unwrap().ends_with('^'));
    }

    #[test]
    fn multi_line_span_clamps_to_start_line() {
        // Span crosses a newline: caret runs from start column to end-of-line,
        // with no usize-underflow panic.
        let f = file("`abc\ndef");
        let r = f.render(&diag((0, 8), "unterminated template literal"));
        let src_line = r.lines().nth(2).unwrap();
        let caret_line = r.lines().nth(3).unwrap();
        assert_eq!(src_line, "   `abc");
        assert_eq!(caret_line, "   ^^^^");
    }

    #[test]
    fn long_line_is_clamped_to_a_window_with_correct_caret() {
        // 200 `a`s, a `;` at offset 200, 200 more `a`s: the echo must be
        // O(window), cut on both sides, with the caret still under the `;`.
        let src = format!("{};{}", "a".repeat(200), "a".repeat(200));
        let f = file(&src);
        let r = f.render(&diag((200, 201), "unknown character `;`"));
        let src_line = r.lines().nth(2).unwrap();
        assert_eq!(
            src_line,
            format!("   …{};{}…", "a".repeat(60), "a".repeat(60))
        );
        let caret_line = r.lines().nth(3).unwrap();
        assert_eq!(caret_line, format!("   {}^", " ".repeat(61)));
    }

    #[test]
    fn huge_span_renders_in_o_window_bytes() {
        // A single diagnostic whose span covers a multi-megabyte one-line
        // lexeme (an unterminated string spans the rest of the line) must
        // emit O(window) bytes, never O(span) — the module-header guarantee.
        let src = format!("\"{}", "a".repeat(2_000_000));
        let f = file(&src);
        let r = f.render(&diag((0, src.len() as u32), "unterminated string literal"));
        assert!(r.len() < 1_000, "rendered {} bytes", r.len());
        // The echoed span keeps its head and tail around the cut marker …
        let src_line = r.lines().nth(2).unwrap();
        assert!(src_line.contains('…'), "{src_line}");
        assert!(src_line.starts_with("   \"aaa"), "{src_line}");
        assert!(src_line.ends_with("aaa"), "{src_line}");
        // … and the caret run is capped to the echoed span width.
        let caret_line = r.lines().nth(3).unwrap();
        assert_eq!(caret_line, format!("   {}", "^".repeat(2 * 60 + 1)));
    }

    #[test]
    fn control_characters_in_echoed_line_become_placeholders() {
        // A raw ESC in the source must not pass through to stderr.
        let f = file("a\u{1b}b ;");
        let r = f.render(&diag((4, 5), "unknown character `;`"));
        assert!(!r.contains('\u{1b}'), "{r:?}");
        let src_line = r.lines().nth(2).unwrap();
        assert_eq!(src_line, "   a\u{FFFD}b ;");
        // One-for-one replacement keeps the caret column correct.
        assert_eq!(r.lines().nth(3).unwrap(), "       ^");
    }

    #[test]
    fn tab_inside_span_keeps_caret_width_honest() {
        // `let s = "a\tb` — the unterminated-string span contains a tab. It
        // is echoed as one space so the char-counted caret run ends exactly
        // under the echoed span at ANY terminal tab width.
        let f = file("let s = \"a\tb");
        let r = f.render(&diag((8, 12), "unterminated string literal"));
        let src_line = r.lines().nth(2).unwrap();
        let caret_line = r.lines().nth(3).unwrap();
        assert_eq!(src_line, "   let s = \"a b");
        assert_eq!(caret_line, format!("   {}{}", " ".repeat(8), "^".repeat(4)));
        assert_eq!(
            src_line.chars().count(),
            caret_line.chars().count(),
            "caret run must end exactly under the echoed span"
        );
    }

    #[test]
    fn escape_for_terminal_covers_shared_invisible_set() {
        // Managed-panic path reuses this; raw bidi/ZW must never survive.
        let samples = [
            ('\u{00AD}', "\\u{AD}"),
            ('\u{061C}', "\\u{61C}"),  // Arabic letter mark
            ('\u{180E}', "\\u{180E}"), // Mongolian vowel separator (default-ignorable)
            ('\u{200B}', "\\u{200B}"),
            ('\u{200E}', "\\u{200E}"),
            ('\u{202A}', "\\u{202A}"),
            ('\u{202E}', "\\u{202E}"),
            ('\u{2060}', "\\u{2060}"),
            ('\u{2066}', "\\u{2066}"),
            ('\u{FEFF}', "\\u{FEFF}"),
            ('\u{0000}', "\\u{0}"),
            ('\u{001B}', "\\u{1B}"),
        ];
        for (c, esc) in samples {
            let out = escape_for_terminal(&format!("boom{c}txt"));
            assert_eq!(out, format!("boom{esc}txt"), "char U+{:X}", c as u32);
            assert!(
                !out.chars().any(is_invisible),
                "raw invisible leaked: {out:?}"
            );
            assert!(!out.contains(c), "raw scalar leaked for U+{:X}", c as u32);
        }
        assert_eq!(escape_for_terminal("a\nb\tc"), "a\\nb\\tc");
    }

    #[test]
    fn path_escape_mongolian_vowel_separator_is_visible() {
        // R-M3-11: U+180E is default-ignorable; must never appear raw in a
        // path record, and must render as a visible `\u{180E}` escape.
        let mvs = '\u{180E}';
        assert!(is_invisible(mvs), "U+180E must be classified invisible");
        let path = format!("a{mvs}b.ono");
        let escaped = escape_os_str(std::ffi::OsStr::new(&path));
        assert!(
            escaped.contains("\\u{180E}"),
            "path must emit visible escape: {escaped}"
        );
        assert!(
            !escaped.contains(mvs),
            "raw U+180E must not appear: {escaped:?}"
        );
        // Controls, bidi isolates/overrides still covered by shared predicate.
        for c in ['\u{0001}', '\u{202E}', '\u{2066}', '\u{2069}'] {
            assert!(is_invisible(c), "U+{:X}", c as u32);
            let p = format!("x{c}y.ono");
            let e = escape_os_str(std::ffi::OsStr::new(&p));
            assert!(!e.contains(c), "raw U+{:X} in {e:?}", c as u32);
            assert!(
                e.contains(&format!("\\u{{{:X}}}", c as u32)),
                "missing escape in {e}"
            );
        }
    }

    #[test]
    fn arabic_letter_mark_never_raw_in_path_or_echo() {
        // U+061C is a bidi format scalar outside char::is_control(); R-M3-11
        // requires escaping it through the shared is_invisible predicate.
        let mark = '\u{061C}';
        assert!(is_invisible(mark));
        assert!(!mark.is_control());
        let path = format!("bad{mark}name.ono");
        let escaped = escape_os_str(std::ffi::OsStr::new(&path));
        assert!(
            escaped.contains("\\u{61C}"),
            "path must escape U+061C: {escaped}"
        );
        assert!(
            !escaped.contains(mark),
            "raw U+061C must not appear in path: {escaped:?}"
        );
        let term = escape_for_terminal(&path);
        assert!(term.contains("\\u{61C}"), "{term}");
        assert!(!term.contains(mark), "{term:?}");
        // Diagnostic echo path: invisible → U+FFFD placeholder one-for-one.
        let src = format!("a{mark}b ;");
        let f = file(&src);
        let start = 3 + mark.len_utf8() as u32;
        let r = f.render(&diag((start, start + 1), "unknown character `;`"));
        assert!(!r.contains(mark), "U+061C passed raw through echo: {r:?}");
        let src_line = r.lines().nth(2).unwrap();
        assert_eq!(src_line, "   a\u{FFFD}b ;");
    }

    #[test]
    fn sanctioned_invisible_set_covers_ranges_and_rejects_adjacent() {
        // Explicit policy table (is_invisible): every included range endpoint
        // is invisible; immediate neighbors outside the range stay visible
        // (unless themselves covered by another arm or char::is_control).
        let ranges: &[(u32, u32)] = &[
            (0x00AD, 0x00AD),
            (0x034F, 0x034F),
            (0x0600, 0x0605),
            (0x061C, 0x061C),
            (0x06DD, 0x06DD),
            (0x070F, 0x070F),
            (0x08E2, 0x08E2),
            (0x115F, 0x1160),
            (0x17B4, 0x17B5),
            (0x180B, 0x180F),
            (0x200B, 0x200F),
            (0x2028, 0x202F),
            (0x205F, 0x206F),
            (0x3164, 0x3164),
            (0xFE00, 0xFE0F),
            (0xFEFF, 0xFEFF),
            (0xFFA0, 0xFFA0),
            (0xFFF0, 0xFFF8),
            (0x110BD, 0x110BD),
            (0x110CD, 0x110CD),
            (0x13430, 0x13438),
            (0x1BCA0, 0x1BCA3),
            (0x1D173, 0x1D17A),
            (0xE0000, 0xE0FFF),
        ];
        for &(lo, hi) in ranges {
            for u in lo..=hi {
                let c = char::from_u32(u).expect("scalar");
                assert!(is_invisible(c), "U+{u:X} must be invisible");
            }
            // Adjacent nonmembers (when they are real scalars and not controls
            // covered by another range) must remain visible.
            for edge in [lo.wrapping_sub(1), hi.wrapping_add(1)] {
                if let Some(c) = char::from_u32(edge) {
                    if c.is_control() {
                        continue;
                    }
                    let covered_elsewhere = ranges.iter().any(|&(a, b)| edge >= a && edge <= b);
                    if covered_elsewhere {
                        continue;
                    }
                    assert!(
                        !is_invisible(c),
                        "adjacent nonmember U+{edge:X} must stay visible"
                    );
                }
            }
        }
        // Ordinary word characters stay visible.
        for c in ['a', 'Z', '0', '_', '.', '/', '中'] {
            assert!(!is_invisible(c), "{c:?}");
        }
    }

    #[test]
    fn syriac_abbreviation_mark_never_raw_in_shared_renderers() {
        // U+070F is General_Category=Cf (not Default_Ignorable) and must still
        // escape through the ONE shared policy (R-M3-11/13).
        let mark = '\u{070F}';
        assert!(is_invisible(mark), "U+070F must be classified invisible");
        assert!(!mark.is_control());
        let path = format!("bad{mark}name.ono");
        let escaped = escape_os_str(std::ffi::OsStr::new(&path));
        assert_eq!(
            escaped, "\"bad\\u{70F}name.ono\"",
            "path must render visible escape: {escaped}"
        );
        assert!(
            !escaped.contains(mark) && !escaped.as_bytes().contains(&0xDC),
            "raw U+070F must not appear: {escaped:?}"
        );
        let term = escape_for_terminal(&path);
        assert!(term.contains("\\u{70F}"), "{term}");
        assert!(!term.contains(mark), "{term:?}");
        // Diagnostic echo → U+FFFD one-for-one.
        let src = format!("a{mark}b ;");
        let f = file(&src);
        let start = 3 + mark.len_utf8() as u32;
        let r = f.render(&diag((start, start + 1), "unknown character `;`"));
        assert!(!r.contains(mark), "U+070F passed raw through echo: {r:?}");
        let src_line = r.lines().nth(2).unwrap();
        assert_eq!(src_line, "   a\u{FFFD}b ;");
        // Lexer message path uses the same predicate (char_display).
        assert_eq!(crate::lexer::char_display(mark), "U+070F");
    }

    #[test]
    fn invisible_format_characters_in_echoed_line_become_placeholders() {
        // U+200B (zero width space) and U+202E (bidi RLO — Trojan source)
        // must never reach stderr raw through the echo; one-for-one U+FFFD
        // keeps the caret column correct.
        for c in ['\u{200B}', '\u{202E}'] {
            let src = format!("a{c}b ;");
            let f = file(&src);
            let start = 3 + c.len_utf8() as u32; // the `;`
            let r = f.render(&diag((start, start + 1), "unknown character `;`"));
            assert!(!r.contains(c), "U+{:04X} passed raw: {r:?}", c as u32);
            let src_line = r.lines().nth(2).unwrap();
            assert_eq!(src_line, "   a\u{FFFD}b ;", "U+{:04X}", c as u32);
            assert_eq!(r.lines().nth(3).unwrap(), "       ^");
        }
    }

    #[test]
    #[should_panic(expected = "wrong file")]
    fn rendering_a_foreign_diagnostic_panics() {
        let f = file("let x = 1");
        let d = Diagnostic {
            code: Code::E0001,
            span: Span {
                file: FileId(7),
                start: 0,
                end: 1,
            },
            message: "not from this file".into(),
            hint: None,
        };
        f.render(&d);
    }

    #[test]
    fn line_col_is_one_based() {
        let f = file("a\nbc");
        assert_eq!(
            f.position(0).unwrap().line_col(),
            (NonZeroU64::new(1).unwrap(), NonZeroU64::new(1).unwrap())
        );
        assert_eq!(
            f.position(2).unwrap().line_col(),
            (NonZeroU64::new(2).unwrap(), NonZeroU64::new(1).unwrap())
        );
        assert_eq!(
            f.position(3).unwrap().line_col(),
            (NonZeroU64::new(2).unwrap(), NonZeroU64::new(2).unwrap())
        );
    }

    #[test]
    fn position_rejects_invalid_offsets() {
        // "é" is two UTF-8 bytes; offset 1 is mid-scalar.
        let f = file("é");
        assert!(matches!(
            f.position(1),
            Err(SourcePositionError::NotUtf8Boundary { offset: 1 })
        ));
        assert!(matches!(
            f.position(100),
            Err(SourcePositionError::BeyondEnd { .. })
        ));
    }

    #[test]
    fn one_based_boundary_coordinates_represent_two_to_the_32() {
        // Both production lookup paths use this conversion: a newline-dense
        // source can have zero-based line u32::MAX, and a single-line source
        // can have an EOF character column with that same zero-based value.
        let eof_line = one_based_coordinate(u32::MAX as u64);
        let eof_column = one_based_coordinate(u32::MAX as u64);
        assert_eq!(eof_line.get(), u32::MAX as u64 + 1);
        assert_eq!(eof_column.get(), u32::MAX as u64 + 1);
    }

    #[test]
    fn line_cols_sorted_rejects_decreasing_offsets() {
        // Source `a\nb`: offsets [2, 0] must not silently return wrong coords.
        let f = file("a\nb");
        let err = f.line_cols_sorted([2, 0]).unwrap_err();
        assert_eq!(
            err,
            SourcePositionError::UnsortedOffset {
                previous: 2,
                offset: 0
            }
        );
    }

    #[test]
    fn line_cols_sorted_accepts_duplicates_and_monotone() {
        let f = file("a\nb");
        // Duplicate offsets are non-decreasing — allowed edge.
        let coords = f.line_cols_sorted([0, 0, 2]).unwrap();
        assert_eq!(coords.len(), 3);
        assert_eq!(coords[0], coords[1]);
        assert_eq!(
            coords[0],
            (NonZeroU64::new(1).unwrap(), NonZeroU64::new(1).unwrap())
        );
        assert_eq!(
            coords[2],
            (NonZeroU64::new(2).unwrap(), NonZeroU64::new(1).unwrap())
        );
    }
}
