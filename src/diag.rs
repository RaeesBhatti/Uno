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

/// One source file plus the offset→line/col map used for rendering.
pub struct SourceFile {
    pub id: FileId,
    pub name: String,
    pub text: String,
    /// Byte offset of the start of each line (line 0 starts at 0).
    line_starts: Vec<u32>,
}

impl SourceFile {
    pub fn new(id: FileId, name: String, text: String) -> Self {
        // The one construction boundary for the u32-span-offset precondition:
        // every downstream `as u32` offset cast (lexer spans, line starts) is
        // justified by this assert, for ALL callers — the CLI rejects
        // oversized files with a friendly error BEFORE construction (see
        // cli.rs `exceeds_source_limit`), so a user can only hit this via a
        // compiler bug, never a big file.
        assert!(
            text.len() <= u32::MAX as usize,
            "source text exceeds u32 span offsets ({} bytes); \
             callers must pre-check with the CLI's `exceeds_source_limit`",
            text.len()
        );
        let mut line_starts = vec![0u32];
        for (i, b) in text.bytes().enumerate() {
            if b == b'\n' {
                line_starts.push(i as u32 + 1);
            }
        }
        SourceFile {
            id,
            name,
            text,
            line_starts,
        }
    }

    /// 1-based line number of a byte offset. Binary search only — no column
    /// character count — so bulk line lookups stay O(log n) even on long lines.
    pub fn line_of(&self, offset: u32) -> u32 {
        let offset = (offset as usize).min(self.text.len()) as u32;
        let line0 = match self.line_starts.binary_search(&offset) {
            Ok(i) => i,
            Err(i) => i - 1,
        };
        line0 as u32 + 1
    }

    /// 1-based (line, column); the column counts characters, not bytes.
    pub fn line_col(&self, offset: u32) -> (u32, u32) {
        let line = self.line_of(offset);
        let offset = (offset as usize).min(self.text.len());
        let ls = self.line_starts[(line - 1) as usize] as usize;
        let col = safe_slice(&self.text, ls, offset).chars().count() + 1;
        (line, col as u32)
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
        let (line, col) = self.line_col(d.span.start);
        let (ls, le) = self.line_bounds(line as usize - 1);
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

        let mut out = String::new();
        out.push_str(&format!("error[{}]: {}\n", d.code.as_str(), d.message));
        out.push_str(&format!("  --> {}:{}:{}\n", self.name, line, col));
        out.push_str(&format!("   {echoed}\n"));
        out.push_str(&format!("   {pad}{}\n", "^".repeat(width)));
        if let Some(h) = &d.hint {
            out.push_str(&format!("   help: {h}\n"));
        }
        out
    }
}

/// Characters of source echoed on each side of a rendered span (see the
/// module header; the choice is recorded in DECISIONS.md).
const RENDER_CONTEXT_CHARS: usize = 60;

/// Control characters plus the common zero-width/directional format
/// characters. The crate has no Unicode tables (zero-dependency ruling), so
/// this is a small explicit list of the invisible troublemakers rather than
/// a full General_Category=Cf test. The ONE predicate (law 6) shared by the
/// renderer's echo sanitizer and the lexer's message paths (`char_display`,
/// unknown-escape messages).
pub(crate) fn is_invisible(c: char) -> bool {
    c.is_control()
        || matches!(
            c,
            '\u{00AD}'                 // soft hyphen
            | '\u{200B}'..='\u{200F}'  // zero-widths, LRM/RLM
            | '\u{2028}'..='\u{202E}'  // line/para separators, bidi embeds
            | '\u{2060}'..='\u{2064}'  // word joiner, invisible operators
            | '\u{2066}'..='\u{2069}'  // bidi isolates
            | '\u{FEFF}' // zero-width no-break space (BOM)
        )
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
        SourceFile::new(FileId(0), "demo.ono".into(), text.into())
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
        assert_eq!(f.line_col(0), (1, 1));
        assert_eq!(f.line_col(2), (2, 1));
        assert_eq!(f.line_col(3), (2, 2));
    }
}
