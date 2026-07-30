//! The Ono lexer (spec §2).
//!
//! Emits spanned tokens, a trivia side-table (comments and blank-line runs,
//! for the M3 formatter), and diagnostics. Newline tokens are significant
//! (§2.4); a single post-pass deletes each run of consecutive Newlines whose
//! next token is a §2.4 continuation token. The full lexer ↔ parser newline
//! contract is recorded in DECISIONS.md.

use crate::diag::{Code, Diagnostic, FileId, SourceFile, Span, is_invisible};
use crate::token::{Token, TokenKind, keyword};

/// First exact origin difference between a lexer product and a SourceFile.
/// Crate-private implementation detail (R-M3-14 / AGENTS.md law 7); the
/// stable public error surface is `parser::ParseInputErrorKind`.
///
/// ```compile_fail
/// use ono::lexer::ParseOriginMismatch;
/// let _ = ParseOriginMismatch::FileId;
/// ```
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum ParseOriginMismatch {
    FileId,
    Name,
    Bytes,
}

/// Exact source origin carried by a lexer product (R-M2-21 / R-M3-14).
/// Private fields: `FileId` + name + exact source bytes, not a hash.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct ExactSourceOrigin {
    file_id: FileId,
    name: std::ffi::OsString,
    bytes: String,
}

impl ExactSourceOrigin {
    pub(crate) fn from_file(file: &SourceFile) -> Self {
        ExactSourceOrigin {
            file_id: file.id(),
            name: file.name().to_os_string(),
            bytes: file.text().to_string(),
        }
    }

    pub(crate) fn matches_file(&self, file: &SourceFile) -> Result<(), ParseOriginMismatch> {
        if self.file_id != file.id() {
            return Err(ParseOriginMismatch::FileId);
        }
        if self.name.as_os_str() != file.name() {
            return Err(ParseOriginMismatch::Name);
        }
        if self.bytes != file.text() {
            return Err(ParseOriginMismatch::Bytes);
        }
        Ok(())
    }

    #[allow(dead_code)]
    pub(crate) fn file_id(&self) -> FileId {
        self.file_id
    }
}

/// Everything the lexer produces for one file. Indivisible private product:
/// tokens, trivia, diagnostics, and exact-source origin (R-M3-14).
///
/// ```compile_fail
/// use ono::diag::{FileId, SourceFile, SourceFileInput};
/// use ono::lexer;
/// let file = SourceFile::new(SourceFileInput {
///     id: FileId(0),
///     name: "t.ono".into(),
///     text: "let x = 1\n".into(),
/// }).unwrap();
/// let mut lexed = lexer::lex(&file);
/// lexed.diagnostics().clear();
/// ```
pub struct LexOutput {
    tokens: Vec<Token>,
    trivia: Vec<Trivia>,
    diagnostics: Vec<Diagnostic>,
    origin: ExactSourceOrigin,
}

impl LexOutput {
    pub fn tokens(&self) -> &[Token] {
        &self.tokens
    }

    pub fn trivia(&self) -> &[Trivia] {
        &self.trivia
    }

    pub fn diagnostics(&self) -> &[Diagnostic] {
        &self.diagnostics
    }

    pub(crate) fn origin(&self) -> &ExactSourceOrigin {
        &self.origin
    }

    /// Consume the product into owned parts for the parser only.
    pub(crate) fn into_parts(
        self,
    ) -> (Vec<Token>, Vec<Trivia>, Vec<Diagnostic>, ExactSourceOrigin) {
        (self.tokens, self.trivia, self.diagnostics, self.origin)
    }
}

/// First-class trivia entry: a span plus a kind. Doc-ness is recorded here —
/// M2 moves doc trivia onto declarations and must not re-read source text to
/// tell `///` from `//` (one source of truth, CLAUDE.md law 6). Blank-line
/// RUNS are entries in their own right (one entry per run) so the formatter
/// keeps a carrier for blank lines once the parser consumes Newline tokens.
#[derive(Debug, Clone, PartialEq)]
pub struct Trivia {
    pub kind: TriviaKind,
    pub span: Span,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum TriviaKind {
    Comment,
    DocComment,
    BlankLine,
}

/// Lex one file. Taking the [`SourceFile`] itself (not a loose
/// `(FileId, &str)` pair) makes an id/text mismatch with the file used for
/// diagnostic rendering unrepresentable (AGENTS.md law 1), and
/// `SourceFile::new` has already validated the u32-span-offset precondition,
/// so every `as u32` offset cast below is justified by construction.
pub fn lex(file: &SourceFile) -> LexOutput {
    let mut out = Lexer::new(file.id(), file.text()).run();
    out.origin = ExactSourceOrigin::from_file(file);
    out
}

/// §3.1 — Int literals must fit in ±(2^53 − 1).
const MAX_SAFE_INT: u64 = (1 << 53) - 1;

/// One entry per template currently being lexed: the brace depth of its open
/// hole (counted on lexed `{`/`}` TOKENS, never raw characters) and the
/// offset of its opening backtick (for unterminated-template spans).
struct TemplateState {
    brace_depth: u32,
    open: usize,
}

/// Active JSX element body (R-JSX free text / R-JSX-EMBED): free text + `${` holes.
/// `brace_depth` counts `{`/`}` tokens inside a splice hole (same as templates).
struct EmbedState {
    /// Opening host/component tag name (`script`, `div`, `TodoItem`, …).
    tag: String,
    /// Byte offset of the body start (right after the opening `>`).
    body_open: usize,
    brace_depth: u32,
    /// `script` / `style`: raw host text until `</tag>` (string-aware).
    /// Other tags: normal free text until `</`, nested `<…>`, `{…}`, or `${…}`.
    raw: bool,
}

/// How a free-text segment ends when flushed to a token.
enum JsxTextEnd {
    /// End of body (or text before `{` / nested tag): Complete or Tail.
    CompleteOrTail,
    /// `${` splice starts: Head or Middle.
    HeadOrMiddle {
        tag: String,
        body_open: usize,
        raw: bool,
    },
}

struct Lexer<'a> {
    file: FileId,
    text: &'a str,
    pos: usize,
    tokens: Vec<Token>,
    trivia: Vec<Trivia>,
    diags: Vec<Diagnostic>,
    templates: Vec<TemplateState>,
    /// Stack of open JSX embed holes (`${` … `}` inside script/style bodies).
    embeds: Vec<EmbedState>,
    /// Whether the current line has produced a token or comment yet
    /// (blank-line detection for the trivia table).
    line_has_content: bool,
    line_start: usize,
    /// Pending blank-line run: (start of first blank line, end incl. `\n`).
    blank_run: Option<(usize, usize)>,
}

impl<'a> Lexer<'a> {
    fn new(file: FileId, text: &'a str) -> Self {
        Lexer {
            file,
            text,
            pos: 0,
            tokens: Vec::new(),
            trivia: Vec::new(),
            diags: Vec::new(),
            templates: Vec::new(),
            embeds: Vec::new(),
            line_has_content: false,
            line_start: 0,
            blank_run: None,
        }
    }

    fn run(mut self) -> LexOutput {
        // A leading UTF-8 BOM is skipped (DECISIONS.md).
        if self.text.starts_with('\u{FEFF}') {
            self.pos = '\u{FEFF}'.len_utf8();
            self.line_start = self.pos;
        }
        while let Some(c) = self.peek() {
            match c {
                ' ' | '\t' => {
                    self.bump();
                }
                '\n' => self.newline(1),
                '\r' if self.peek_at(1) == Some('\n') => self.newline(2), // CRLF (DECISIONS.md)
                '\r' => self.lone_cr_error(false),
                '/' => self.slash(),
                '"' => self.string(),
                '`' => {
                    let open = self.pos;
                    self.bump();
                    self.template_text(open, open, true);
                }
                '{' => {
                    // Inside a template / embed splice hole, `{` TOKENS deepen the hole.
                    if let Some(t) = self.templates.last_mut() {
                        t.brace_depth += 1;
                    }
                    if let Some(e) = self.embeds.last_mut() {
                        e.brace_depth += 1;
                    }
                    self.single(TokenKind::LBrace);
                }
                '}' => self.rbrace(),
                '0'..='9' => self.number(),
                'a'..='z' | 'A'..='Z' => self.ident(),
                '_' => self.underscore(),
                // R-JSX: `<Name` / `<>` open an element (free-text / raw body).
                '<' if self.peek_jsx_open().is_some() => {
                    self.lex_jsx_element();
                }
                _ => self.operator(c),
            }
        }
        // EOF inside template holes (`${x at EOF) — the text-scanning paths
        // report their own EOF, popping their state first. Every remaining
        // suspended template is unterminated and each gets its own E0009
        // naming its own opening backtick (an error is never silent, law 4):
        // `` `a${`b${`c `` at EOF is THREE unterminated templates.
        while let Some(t) = self.templates.pop() {
            self.error(
                Code::E0009,
                t.open,
                self.pos,
                "unterminated template literal",
                Some("templates close with a backtick".into()),
            );
        }
        // EOF inside a script/style `${` splice hole (body scanner reports its own
        // unclosed tag; a dangling hole still needs a diagnostic).
        while let Some(e) = self.embeds.pop() {
            self.error(
                Code::E0011,
                e.body_open,
                self.pos,
                format!("unclosed `${{…}}` splice in `<{}>` embed", e.tag),
                Some("close the splice with `}`".into()),
            );
        }
        self.flush_blank_run();
        let eof = self.pos;
        self.tokens.push(Token {
            kind: TokenKind::Eof,
            span: self.span(eof, eof),
        });
        let tokens = suppress_newline_runs(std::mem::take(&mut self.tokens));
        LexOutput {
            tokens,
            trivia: self.trivia,
            diagnostics: self.diags,
            // `lex` overwrites with the exact SourceFile origin (name + bytes).
            origin: ExactSourceOrigin {
                file_id: self.file,
                name: std::ffi::OsString::new(),
                bytes: String::new(),
            },
        }
    }

    // ── low-level helpers ──────────────────────────────────────────────

    fn peek(&self) -> Option<char> {
        self.text[self.pos..].chars().next()
    }

    fn peek_at(&self, n: usize) -> Option<char> {
        self.text[self.pos..].chars().nth(n)
    }

    fn bump(&mut self) -> Option<char> {
        let c = self.peek()?;
        self.pos += c.len_utf8();
        Some(c)
    }

    fn starts_with(&self, s: &str) -> bool {
        self.text[self.pos..].starts_with(s)
    }

    fn span(&self, start: usize, end: usize) -> Span {
        Span {
            file: self.file,
            start: start as u32,
            end: end as u32,
        }
    }

    fn error(
        &mut self,
        code: Code,
        start: usize,
        end: usize,
        message: impl Into<String>,
        hint: Option<String>,
    ) {
        // Every lexer diagnostic corresponds to consumed source on the
        // current line — an error-only line is not a BlankLine in the trivia
        // table, and must not merge the blank runs around it into one.
        self.flush_blank_run();
        self.line_has_content = true;
        self.diags.push(Diagnostic {
            code,
            span: self.span(start, end),
            message: message.into(),
            hint,
        });
    }

    fn push_token(&mut self, kind: TokenKind, start: usize) {
        self.flush_blank_run();
        self.line_has_content = true;
        let span = self.span(start, self.pos);
        self.tokens.push(Token { kind, span });
    }

    fn single(&mut self, kind: TokenKind) {
        let start = self.pos;
        self.bump();
        self.push_token(kind, start);
    }

    fn multi(&mut self, kind: TokenKind, chars: usize) {
        let start = self.pos;
        for _ in 0..chars {
            self.bump();
        }
        self.push_token(kind, start);
    }

    // ── newlines & blank-line trivia ───────────────────────────────────

    fn newline(&mut self, bytes: usize) {
        let start = self.pos;
        self.pos += bytes;
        if !self.line_has_content {
            // The line just closed was blank: extend the pending run.
            let run_start = self.blank_run.map_or(self.line_start, |(s, _)| s);
            self.blank_run = Some((run_start, self.pos));
        }
        // Every newline is a token, blank lines included — the §2.4
        // suppression pass deletes whole runs before continuation tokens.
        self.tokens.push(Token {
            kind: TokenKind::Newline,
            span: self.span(start, self.pos),
        });
        self.line_has_content = false;
        self.line_start = self.pos;
    }

    fn flush_blank_run(&mut self) {
        if let Some((start, end)) = self.blank_run.take() {
            self.trivia.push(Trivia {
                kind: TriviaKind::BlankLine,
                span: self.span(start, end),
            });
        }
    }

    fn lone_cr_error(&mut self, in_string: bool) {
        let start = self.pos;
        self.bump();
        // DECISIONS.md: a lone `\r` falls to the unknown-character error;
        // inside a plain string it additionally hints at `\u{D}`.
        let hint = in_string.then(|| {
            "the escape set has no \\r; write \\u{D} for a literal carriage return".into()
        });
        self.error(
            Code::E0001,
            start,
            self.pos,
            "unknown character U+000D (carriage return)",
            hint,
        );
    }

    // ── comments (trivia) ──────────────────────────────────────────────

    fn slash(&mut self) {
        let start = self.pos;
        if self.peek_at(1) == Some('/') {
            self.bump();
            self.bump();
            let kind = if self.peek() == Some('/') {
                self.bump();
                TriviaKind::DocComment // §2.1 — `///`
            } else {
                TriviaKind::Comment // §2.1 — `//`
            };
            while let Some(c) = self.peek() {
                if c == '\n' || (c == '\r' && self.peek_at(1) == Some('\n')) {
                    break;
                }
                if c == '\r' {
                    // A lone \r mid-comment follows the lone-\r rule
                    // (DECISIONS.md) — never silently swallowed as an
                    // invisible comment payload byte. Mirrors the
                    // plain-string path.
                    self.lone_cr_error(false);
                    continue;
                }
                self.bump();
            }
            self.flush_blank_run();
            self.line_has_content = true; // a comment-only line is not blank
            self.trivia.push(Trivia {
                kind,
                span: self.span(start, self.pos),
            });
        } else if self.peek_at(1) == Some('*') {
            self.bump();
            self.bump();
            // Recovery (DECISIONS.md, beside the single-quote rule): the user
            // meant the body as a comment, so it must never lex as live Ono
            // code — `/* see §4 */` is ONE pointed error, not E0008 plus a
            // bogus unknown-character cascade. If the nearest `*/` exists
            // (even on a later line), the whole comment is consumed and
            // spanned; if not, consume only to the end of the current line so
            // an unclosed `/*` never swallows the rest of the file.
            match self.text[self.pos..].find("*/") {
                Some(i) => self.pos += i + 2,
                None => {
                    let rest = &self.text[self.pos..];
                    self.pos += rest.find(['\n', '\r']).unwrap_or(rest.len());
                }
            }
            self.error(
                Code::E0008,
                start,
                self.pos,
                "block comments are not supported",
                Some("Ono has no block comments; use `//` line comments (§2.1)".into()),
            );
        } else {
            self.single(TokenKind::Slash);
        }
    }

    // ── identifiers & keywords (§2.2, §2.6) ────────────────────────────

    fn ident(&mut self) {
        let start = self.pos;
        let first = self.bump().expect("ident() called at a letter");
        while matches!(self.peek(), Some('a'..='z' | 'A'..='Z' | '0'..='9')) {
            self.bump();
        }
        if self.peek() == Some('_') {
            // snake_case & friends: §2.2 makes casing syntax, and `_` is not
            // an identifier character anywhere (DECISIONS.md). Consume the
            // whole run so one pointed error covers it.
            while matches!(self.peek(), Some('a'..='z' | 'A'..='Z' | '0'..='9' | '_')) {
                self.bump();
            }
            let text = self.text[start..self.pos].to_string();
            let hint = camel_hint(&text, first.is_ascii_uppercase());
            self.error(
                Code::E0010,
                start,
                self.pos,
                format!(
                    "`_` is not allowed in identifiers: `{}`",
                    truncate_lexeme(&text)
                ),
                hint,
            );
            return;
        }
        let text = &self.text[start..self.pos];
        let kind = keyword(text).unwrap_or_else(|| {
            if first.is_ascii_lowercase() {
                TokenKind::LowerIdent(text.to_string())
            } else {
                TokenKind::UpperIdent(text.to_string())
            }
        });
        self.push_token(kind, start);
    }

    fn underscore(&mut self) {
        let start = self.pos;
        self.bump();
        if matches!(self.peek(), Some('a'..='z' | 'A'..='Z' | '0'..='9' | '_')) {
            while matches!(self.peek(), Some('a'..='z' | 'A'..='Z' | '0'..='9' | '_')) {
                self.bump();
            }
            let text = self.text[start..self.pos].to_string();
            self.error(
                Code::E0010,
                start,
                self.pos,
                format!(
                    "`_` cannot start an identifier: `{}`",
                    truncate_lexeme(&text)
                ),
                Some("`_` stands alone only as the wildcard pattern (§4.5)".into()),
            );
        } else {
            self.push_token(TokenKind::Underscore, start);
        }
    }

    // ── numbers (§2.3, §3.1; edge rules in DECISIONS.md) ───────────────

    fn number(&mut self) {
        let start = self.pos;

        // Hex: 0x / 0X, digits case-insensitive; `0x` with no digits errors.
        if self.peek() == Some('0') && matches!(self.peek_at(1), Some('x' | 'X')) {
            self.bump();
            self.bump();
            let ndigits = self.digit_run(16);
            if ndigits == 0 {
                // Consume any adjacent identifier-character run so the ONE
                // error covers the whole lexeme (the adjacency rule,
                // DECISIONS.md): `0xzz` must not leave a live `zz` token —
                // the same recovery adjacency_error applies to `0xFG`.
                while matches!(self.peek(), Some('a'..='z' | 'A'..='Z' | '0'..='9' | '_')) {
                    self.bump();
                }
                self.error(
                    Code::E0006,
                    start,
                    self.pos,
                    "hex literal needs at least one digit after `0x`",
                    None,
                );
                return;
            }
            if self.adjacency_error(start) {
                return;
            }
            let cleaned: String = self.text[start + 2..self.pos]
                .chars()
                .filter(|c| *c != '_')
                .collect();
            // from_str_radix is overflow-safe: an over-length literal errs
            // instead of silently wrapping back into range (CLAUDE.md law 4).
            match u64::from_str_radix(&cleaned, 16) {
                Ok(v) if v <= MAX_SAFE_INT => self.push_token(TokenKind::Int(v as i64), start),
                _ => self.int_range_error(start),
            }
            return;
        }

        // Decimal / Float.
        self.digit_run(10);
        let int_run_end = self.pos;
        let mut is_float = false;
        // A `.` is part of a Float only when immediately followed by a digit
        // (dot backoff, DECISIONS.md): `1.` is Int-then-Dot, `1..` is
        // Int-then-DotDot.
        if self.peek() == Some('.') && matches!(self.peek_at(1), Some('0'..='9')) {
            self.bump();
            self.digit_run(10);
            is_float = true;
        }
        // `e`/`E` starts an exponent only when followed by an optional sign
        // plus at least one digit (exponent backoff, DECISIONS.md):
        // `1e` is Int `1` + ident `e`.
        let mut e_backoff = false;
        if matches!(self.peek(), Some('e' | 'E')) {
            let (sign, after) = match self.peek_at(1) {
                Some('+') | Some('-') => (1, self.peek_at(2)),
                other => (0, other),
            };
            if matches!(after, Some('0'..='9')) {
                self.bump();
                for _ in 0..sign {
                    self.bump();
                }
                self.digit_run(10);
                is_float = true;
            } else if matches!(
                self.peek_at(1),
                Some('a'..='z' | 'A'..='Z' | '0'..='9' | '_')
            ) {
                // The identifier run starting at the `e`/`E` is longer than
                // that single letter (`1email`, `123eabc`) — the recorded
                // backoff exemption covers exactly `1e`/`1e+`, so this is
                // still the digit/identifier adjacency error.
                self.adjacency_error(start);
                return;
            } else {
                e_backoff = true;
            }
        }
        if !e_backoff && self.adjacency_error(start) {
            return;
        }
        // A leading integer digit run of two or more digits starting with `0`
        // (`0755`) is rejected — JS/TS reject it in strict mode because users
        // mean octal, and Ono has no octal literals (DECISIONS.md). `0`,
        // `0.5`, `0e3`, and exponent digits like `1e05` stay legal.
        let int_run = &self.text[start..int_run_end];
        if int_run.starts_with('0') && int_run.chars().filter(char::is_ascii_digit).count() >= 2 {
            let text = self.text[start..self.pos].to_string();
            self.error(
                Code::E0006,
                start,
                self.pos,
                format!(
                    "leading zeros are not allowed in numeric literals: `{}`",
                    truncate_lexeme(&text)
                ),
                Some("Ono has no octal literals; use decimal or hex (§2.3)".into()),
            );
            return;
        }
        let cleaned: String = self.text[start..self.pos]
            .chars()
            .filter(|c| *c != '_')
            .collect();
        if is_float {
            match cleaned.parse::<f64>() {
                Ok(v) if v.is_finite() => self.push_token(TokenKind::Float(v), start),
                // Ok(±inf) — rounds past f64 (`1e999`); Err is unreachable
                // for the digit shapes scanned above but must not be silent.
                _ => self.error(
                    Code::E0007,
                    start,
                    self.pos,
                    format!(
                        "Float literal `{}` overflows to Infinity",
                        truncate_lexeme(&cleaned)
                    ),
                    Some(
                        "Float is finite only (R-FLOAT-FINITE); there are no Infinity/NaN literals"
                            .into(),
                    ),
                ),
            }
        } else {
            // parse::<u64> is overflow-safe (errs on over-length literals).
            match cleaned.parse::<u64>() {
                Ok(v) if v <= MAX_SAFE_INT => self.push_token(TokenKind::Int(v as i64), start),
                _ => self.int_range_error(start),
            }
        }
    }

    /// Consume digits of `radix` and underscores; underscores are legal only
    /// BETWEEN digits (DECISIONS.md). Returns the digit count.
    fn digit_run(&mut self, radix: u32) -> u32 {
        let mut count = 0u32;
        let mut prev_digit = false;
        let mut reported = false;
        loop {
            match self.peek() {
                Some(c) if c.is_digit(radix) => {
                    self.bump();
                    count += 1;
                    prev_digit = true;
                }
                Some('_') => {
                    let s = self.pos;
                    self.bump();
                    let next_digit = self.peek().is_some_and(|c| c.is_digit(radix));
                    if !(reported || prev_digit && next_digit) {
                        self.error(
                            Code::E0006,
                            s,
                            self.pos,
                            "underscores in numeric literals must sit between digits",
                            None,
                        );
                        reported = true;
                    }
                    prev_digit = false;
                }
                _ => return count,
            }
        }
    }

    /// A digit run immediately followed by identifier characters is a lex
    /// error (DECISIONS.md) — under bare maximal munch `0b101` would lex as
    /// Int 0 + ident `b101` with zero diagnostics. The `e`/`E` exponent
    /// backoff is the recorded exception and is handled by the caller.
    fn adjacency_error(&mut self, start: usize) -> bool {
        if !matches!(self.peek(), Some('a'..='z' | 'A'..='Z')) {
            return false;
        }
        let run_start = self.pos;
        while matches!(self.peek(), Some('a'..='z' | 'A'..='Z' | '0'..='9' | '_')) {
            self.bump();
        }
        let lit = self.text[start..run_start].to_string();
        let run = self.text[run_start..self.pos].to_string();
        let hint = (lit == "0" && matches!(run.chars().next(), Some('b' | 'B' | 'o' | 'O')))
            .then(|| "Ono has no binary or octal literals; use decimal or hex (§2.3)".into());
        self.error(
            Code::E0006,
            start,
            self.pos,
            format!(
                "numeric literal `{}` immediately followed by identifier characters `{}`",
                truncate_lexeme(&lit),
                truncate_lexeme(&run)
            ),
            hint,
        );
        true
    }

    fn int_range_error(&mut self, start: usize) {
        let text = self.text[start..self.pos].to_string();
        self.error(
            Code::E0005,
            start,
            self.pos,
            format!(
                "Int literal `{}` is outside ±(2^53 − 1) (§3.1)",
                truncate_lexeme(&text)
            ),
            None,
        );
    }

    // ── strings (§2.3; negative space per DECISIONS.md) ────────────────

    fn string(&mut self) {
        let start = self.pos;
        self.bump(); // opening quote
        let mut value = String::new();
        loop {
            match self.peek() {
                // Raw newline or EOF: unterminated, reported at the end of
                // the line; lexing resumes on the next line so later
                // diagnostics still surface (the newline is NOT consumed).
                None | Some('\n') => {
                    self.unterminated_string(start);
                    return;
                }
                Some('\r') if self.peek_at(1) == Some('\n') => {
                    self.unterminated_string(start);
                    return;
                }
                Some('\r') => self.lone_cr_error(true),
                Some('"') => {
                    self.bump();
                    self.push_token(TokenKind::Str(value), start);
                    return;
                }
                Some('\\') => {
                    if let Some(c) = self.escape(false) {
                        value.push(c);
                    }
                }
                Some(c) => {
                    value.push(c);
                    self.bump();
                }
            }
        }
    }

    fn unterminated_string(&mut self, start: usize) {
        self.error(
            Code::E0002,
            start,
            self.pos,
            "unterminated string literal",
            Some(
                "strings cannot contain raw newlines; use a template `…` for multi-line text"
                    .into(),
            ),
        );
    }

    /// Shared escape scanner for strings and template parts. Templates
    /// additionally accept `\`` and `\$` (DECISIONS.md).
    fn escape(&mut self, in_template: bool) -> Option<char> {
        let start = self.pos;
        self.bump(); // backslash
        match self.peek() {
            Some('n') => {
                self.bump();
                Some('\n')
            }
            Some('t') => {
                self.bump();
                Some('\t')
            }
            Some('\\') => {
                self.bump();
                Some('\\')
            }
            Some('"') => {
                self.bump();
                Some('"')
            }
            Some('`') if in_template => {
                self.bump();
                Some('`')
            }
            Some('$') if in_template => {
                self.bump();
                Some('$')
            }
            Some('u') => {
                self.bump();
                self.unicode_escape(start)
            }
            Some(c) if c != '\n' && c != '\r' => {
                self.bump();
                let set = if in_template {
                    r#"\n \t \\ \" \u{…} \` \$"#
                } else {
                    r#"\n \t \\ \" \u{…}"#
                };
                // Never embed a control/invisible character raw in the
                // message (escape injection; see char_display).
                let msg = if is_invisible(c) {
                    format!("unknown escape: `\\` followed by U+{:04X}", c as u32)
                } else {
                    format!("unknown escape `\\{c}`")
                };
                self.error(
                    Code::E0003,
                    start,
                    self.pos,
                    msg,
                    Some(format!("supported escapes: {set}")),
                );
                None
            }
            _ => {
                self.error(
                    Code::E0003,
                    start,
                    self.pos,
                    "incomplete escape at end of line",
                    None,
                );
                None
            }
        }
    }

    /// `\u{…}` — must denote a Unicode scalar value. The value is clamped
    /// during accumulation so an arbitrarily long escape cannot overflow.
    fn unicode_escape(&mut self, start: usize) -> Option<char> {
        if self.peek() != Some('{') {
            self.error(
                Code::E0004,
                start,
                self.pos,
                r"`\u` must be followed by `{…}`",
                Some(r"write \u{1F600}".into()),
            );
            return None;
        }
        self.bump();
        let mut value: u32 = 0;
        let mut ndigits = 0u32;
        let mut too_big = false;
        let mut bad_digit = false;
        loop {
            match self.peek() {
                Some('}') => {
                    self.bump();
                    break;
                }
                Some(c) if c.is_ascii_hexdigit() => {
                    self.bump();
                    // value stays ≤ 0x110000, so `* 16 + 15` cannot wrap.
                    value = value * 16 + c.to_digit(16).expect("hex digit");
                    if value > 0x10FFFF {
                        value = 0x110000;
                        too_big = true;
                    }
                    ndigits += 1;
                }
                Some(c) if !matches!(c, '"' | '`' | '\n' | '\r') => {
                    let p = self.pos;
                    self.bump();
                    if !bad_digit {
                        // char_display supplies its own quoting and names
                        // control/invisible characters instead of embedding
                        // them raw (escape injection; the crate invariant).
                        self.error(
                            Code::E0004,
                            p,
                            self.pos,
                            format!("non-hex digit {} in `\\u{{…}}` escape", char_display(c)),
                            None,
                        );
                        bad_digit = true;
                    }
                }
                // EOF, closing quote/backtick, or newline: unterminated.
                _ => {
                    self.error(
                        Code::E0004,
                        start,
                        self.pos,
                        r"unterminated `\u{…}` escape",
                        None,
                    );
                    return None;
                }
            }
        }
        if bad_digit {
            return None;
        }
        if ndigits == 0 {
            self.error(Code::E0004, start, self.pos, r"empty `\u{}` escape", None);
            return None;
        }
        if too_big {
            self.error(
                Code::E0004,
                start,
                self.pos,
                r"escape value is larger than the maximum Unicode scalar \u{10FFFF}",
                None,
            );
            return None;
        }
        match char::from_u32(value) {
            Some(c) => Some(c),
            // from_u32 returns None here exactly for surrogates (too-big was
            // handled above) — never unwrap on user input.
            None => {
                self.error(
                    Code::E0004,
                    start,
                    self.pos,
                    format!("\\u{{{value:X}}} is a surrogate, not a Unicode scalar value"),
                    None,
                );
                None
            }
        }
    }

    // ── templates (§2.3; mode stack per PLAN.md) ───────────────────────

    /// Scan template text starting just past the opening backtick
    /// (`from_head`) or the `}` that closed a hole. `open` is the offset of
    /// the template's opening backtick; `seg_start` the offset of this
    /// segment's delimiter (for the token span).
    fn template_text(&mut self, open: usize, seg_start: usize, from_head: bool) {
        let mut value = String::new();
        loop {
            match self.peek() {
                None => {
                    if !from_head {
                        self.templates.pop();
                    }
                    self.error(
                        Code::E0009,
                        open,
                        self.pos,
                        "unterminated template literal",
                        Some("templates close with a backtick".into()),
                    );
                    return;
                }
                Some('`') => {
                    self.bump();
                    let kind = if from_head {
                        TokenKind::TemplateComplete(value)
                    } else {
                        self.templates.pop();
                        TokenKind::TemplateTail(value)
                    };
                    self.push_token(kind, seg_start);
                    return;
                }
                // Only the exact two-character sequence `${` opens a hole; a
                // bare `$` is literal template text (DECISIONS.md).
                Some('$') if self.peek_at(1) == Some('{') => {
                    self.bump();
                    self.bump();
                    let kind = if from_head {
                        self.templates.push(TemplateState {
                            brace_depth: 0,
                            open,
                        });
                        TokenKind::TemplateHead(value)
                    } else {
                        TokenKind::TemplateMiddle(value)
                    };
                    self.push_token(kind, seg_start);
                    return;
                }
                Some('\\') => {
                    if let Some(c) = self.escape(true) {
                        value.push(c);
                    }
                }
                // CRLF in a template part normalizes to \n so checkout line
                // endings never change a program's runtime Strings
                // (DECISIONS.md); a lone \r follows the lone-\r rule.
                Some('\r') if self.peek_at(1) == Some('\n') => {
                    self.bump();
                    self.bump();
                    value.push('\n');
                }
                Some('\r') => self.lone_cr_error(false),
                Some(c) => {
                    value.push(c);
                    self.bump();
                }
            }
        }
    }

    /// `}` is template- and embed-aware: at hole depth 0 of the innermost
    /// template/embed it resumes text scanning; otherwise it is a plain RBrace
    /// (and decrements the hole depth when inside one).
    fn rbrace(&mut self) {
        // Templates nest inside ordinary Ono; prefer template resume first.
        let resume_template = match self.templates.last() {
            Some(t) if t.brace_depth == 0 => Some(t.open),
            _ => None,
        };
        if let Some(open) = resume_template {
            let seg_start = self.pos;
            self.bump();
            self.template_text(open, seg_start, false);
            return;
        }
        let resume_embed = match self.embeds.last() {
            Some(e) if e.brace_depth == 0 => Some((e.tag.clone(), e.body_open, e.raw)),
            _ => None,
        };
        // Embed splice holes are finished inside `lex_jsx_element` (so nested
        // tags do not return mid-hole). A stray depth-0 embed `}` is still an
        // ordinary RBrace.
        if let Some((tag, body_open, raw)) = resume_embed {
            let _ = (tag, body_open, raw);
            if let Some(e) = self.embeds.last_mut() {
                e.brace_depth = e.brace_depth.saturating_sub(1);
            }
            self.single(TokenKind::RBrace);
            return;
        }
        if let Some(t) = self.templates.last_mut() {
            t.brace_depth = t.brace_depth.saturating_sub(1);
        }
        if let Some(e) = self.embeds.last_mut() {
            e.brace_depth = e.brace_depth.saturating_sub(1);
        }
        self.single(TokenKind::RBrace);
    }

    // ── JSX free text / embeds (R-JSX, R-JSX-EMBED) ─────────────────────

    /// True when `<` begins a JSX element or fragment in the lexer.
    ///
    /// Host tags (lowercase), components (PascalCase), and `<>` are claimed when
    /// not in type-argument position: an identifier immediately before `<` means
    /// `List<Int>` / `f<>`, not JSX.
    fn peek_jsx_open(&self) -> Option<()> {
        let rest = &self.text[self.pos..];
        if !rest.starts_with('<') {
            return None;
        }
        if rest.starts_with("<=") {
            return None;
        }
        // Fragment `<>`, but not empty type/generic args `Foo<>` / `f<>` (ident before).
        if rest.starts_with("<>") {
            if self.last_token_is_ident() {
                return None;
            }
            return Some(());
        }
        if rest.starts_with("</") {
            return None;
        }
        // `<Name` — letter start; skip if previous token is an ident (type args).
        let after = &rest[1..];
        let first = after.chars().next()?;
        if !first.is_ascii_alphabetic() {
            return None;
        }
        if self.last_token_is_ident() {
            return None;
        }
        Some(())
    }

    /// Last non-newline token is an identifier (`Foo<>` / `f<>` empty type args).
    fn last_token_is_ident(&self) -> bool {
        self.tokens
            .iter()
            .rev()
            .find(|t| !matches!(t.kind, TokenKind::Newline))
            .is_some_and(|t| {
                matches!(
                    t.kind,
                    TokenKind::UpperIdent(_) | TokenKind::LowerIdent(_)
                )
            })
    }

    /// Lex `</tag>` or `</>` after a finished free-text body.
    fn lex_jsx_close_tag(&mut self, tag: &str) {
        if tag.is_empty() {
            if self.text[self.pos..].starts_with("</>") {
                self.single(TokenKind::Lt);
                self.single(TokenKind::Slash);
                self.single(TokenKind::Gt);
            } else if self.pos < self.text.len() {
                self.error(
                    Code::E0011,
                    self.pos,
                    self.pos,
                    "expected `</>` to close JSX fragment",
                    None,
                );
            }
            return;
        }
        let close = format!("</{tag}>");
        if !self.text[self.pos..].starts_with(&close) {
            if self.pos >= self.text.len() {
                return;
            }
            self.error(
                Code::E0011,
                self.pos,
                self.pos,
                format!("expected `{close}` to close JSX element"),
                None,
            );
            return;
        }
        self.single(TokenKind::Lt);
        self.single(TokenKind::Slash);
        let close_name_start = self.pos;
        self.pos += tag.len();
        let close_first = tag.chars().next().unwrap_or('x');
        let close_kind = if close_first.is_ascii_uppercase() {
            TokenKind::UpperIdent(tag.into())
        } else {
            TokenKind::LowerIdent(tag.into())
        };
        self.push_token(close_kind, close_name_start);
        self.single(TokenKind::Gt);
    }

    /// Lex a full JSX element or fragment, including free-text / raw body and
    /// all `${…}` splices, so nested elements never return mid-hole.
    fn lex_jsx_element(&mut self) {
        // Fragment: <>…</>
        if self.text[self.pos..].starts_with("<>") {
            self.single(TokenKind::Lt);
            self.single(TokenKind::Gt);
            let body_open = self.pos;
            self.lex_jsx_body_to_end("", body_open, false);
            self.lex_jsx_close_tag("");
            return;
        }

        self.single(TokenKind::Lt);
        // Tag name
        let name_start = self.pos;
        while matches!(self.peek(), Some('a'..='z' | 'A'..='Z' | '0'..='9')) {
            self.bump();
        }
        let tag = self.text[name_start..self.pos].to_string();
        if tag.is_empty() {
            self.error(
                Code::E0011,
                name_start,
                self.pos,
                "expected a JSX tag name after `<`",
                None,
            );
            return;
        }
        let first = tag.chars().next().unwrap();
        let name_kind = if first.is_ascii_uppercase() {
            TokenKind::UpperIdent(tag.clone())
        } else {
            TokenKind::LowerIdent(tag.clone())
        };
        self.push_token(name_kind, name_start);

        let self_closing = match self.lex_jsx_open_tag_end() {
            Some(sc) => sc,
            None => return,
        };
        if self_closing {
            return;
        }

        let body_open = self.pos;
        let raw = tag == "script" || tag == "style";
        self.lex_jsx_body_to_end(&tag, body_open, raw);
        self.lex_jsx_close_tag(&tag);
    }

    /// Run free-text / raw body, including every `${splice}`, until the body ends.
    fn lex_jsx_body_to_end(&mut self, tag: &str, body_open: usize, raw: bool) {
        let mut from_head = true;
        let mut seg = body_open;
        loop {
            if raw {
                self.jsx_raw_body(tag, body_open, seg, from_head);
            } else {
                self.jsx_normal_body(tag, body_open, seg, from_head);
            }
            // Body finished (Complete/Tail) when no hole for this tag remains.
            if !self.embeds.last().is_some_and(|e| e.tag == tag) {
                return;
            }
            // Lex Ono tokens of the splice until the closing `}` at hole depth 0.
            self.lex_jsx_splice_tokens();
            // Resume body after `}`.
            if !matches!(self.peek(), Some('}')) {
                self.error(
                    Code::E0011,
                    self.pos,
                    self.pos,
                    "expected `}` to close JSX `${…}` splice",
                    None,
                );
                // Drop the open embed so we do not loop forever.
                self.embeds.pop();
                return;
            }
            let seg_start = self.pos;
            self.bump(); // `}`
            // Do not emit RBrace — template-style: the Tail/Middle token spans
            // from `}` (same as TemplateMiddle/Tail). Parser expects embed
            // Middle/Tail tokens, not an extra RBrace between expr and text.
            from_head = false;
            seg = seg_start;
            // Clear hole depth; body scanner re-pushes on next `${` or pops on Tail.
            if let Some(e) = self.embeds.last_mut() {
                e.brace_depth = 0;
            }
        }
    }

    /// Lex tokens of a `${` splice expression until the matching `}` (not consumed).
    fn lex_jsx_splice_tokens(&mut self) {
        loop {
            match self.peek() {
                None => return,
                Some('}') => {
                    // Depth 0 on the active embed hole → splice ends.
                    let depth = self.embeds.last().map(|e| e.brace_depth).unwrap_or(0);
                    if depth == 0 {
                        return;
                    }
                    // Nested `}` inside the splice expr.
                    if let Some(e) = self.embeds.last_mut() {
                        e.brace_depth = e.brace_depth.saturating_sub(1);
                    }
                    if let Some(t) = self.templates.last_mut() {
                        t.brace_depth = t.brace_depth.saturating_sub(1);
                    }
                    self.single(TokenKind::RBrace);
                }
                Some(' ' | '\t') => {
                    self.bump();
                }
                Some('\n') => self.newline(1),
                Some('\r') if self.peek_at(1) == Some('\n') => self.newline(2),
                Some('\r') => self.lone_cr_error(false),
                Some('/') => self.slash(),
                Some('"') => self.string(),
                Some('`') => {
                    let open = self.pos;
                    self.bump();
                    self.template_text(open, open, true);
                }
                Some('{') => {
                    if let Some(e) = self.embeds.last_mut() {
                        e.brace_depth = e.brace_depth.saturating_add(1);
                    }
                    if let Some(t) = self.templates.last_mut() {
                        t.brace_depth = t.brace_depth.saturating_add(1);
                    }
                    self.single(TokenKind::LBrace);
                }
                Some('0'..='9') => self.number(),
                Some('a'..='z' | 'A'..='Z') => self.ident(),
                Some('_') => self.underscore(),
                Some('<') if self.peek_jsx_open().is_some() => self.lex_jsx_element(),
                Some(c) => self.operator(c),
            }
        }
    }

    /// After the host tag name: attributes then `>` or `/>`.
    /// Returns `Some(self_closing)` or `None` on hard failure.
    fn lex_jsx_open_tag_end(&mut self) -> Option<bool> {
        let mut brace_depth: u32 = 0;
        loop {
            match self.peek() {
                None => {
                    self.error(
                        Code::E0011,
                        self.pos,
                        self.pos,
                        "unclosed JSX opening tag",
                        Some("add `>` or `/>`".into()),
                    );
                    return None;
                }
                Some('>') if brace_depth == 0 => {
                    self.single(TokenKind::Gt);
                    return Some(false);
                }
                Some('/') if brace_depth == 0 && self.peek_at(1) == Some('>') => {
                    self.single(TokenKind::Slash);
                    self.single(TokenKind::Gt);
                    return Some(true);
                }
                Some(' ' | '\t') => {
                    self.bump();
                }
                Some('\n') => self.newline(1),
                Some('\r') if self.peek_at(1) == Some('\n') => self.newline(2),
                Some('\r') => self.lone_cr_error(false),
                Some('/') => self.slash(),
                Some('"') => self.string(),
                Some('`') => {
                    let open = self.pos;
                    self.bump();
                    self.template_text(open, open, true);
                }
                Some('{') => {
                    brace_depth = brace_depth.saturating_add(1);
                    if let Some(t) = self.templates.last_mut() {
                        t.brace_depth += 1;
                    }
                    self.single(TokenKind::LBrace);
                }
                Some('}') => {
                    // Prefer template hole resume if any; else attr brace.
                    let resume_template = match self.templates.last() {
                        Some(t) if t.brace_depth == 0 => true,
                        _ => false,
                    };
                    if resume_template {
                        self.rbrace();
                    } else {
                        brace_depth = brace_depth.saturating_sub(1);
                        if let Some(t) = self.templates.last_mut() {
                            t.brace_depth = t.brace_depth.saturating_sub(1);
                        }
                        self.single(TokenKind::RBrace);
                    }
                }
                Some('0'..='9') => self.number(),
                Some('a'..='z' | 'A'..='Z') => self.ident(),
                Some('_') => self.underscore(),
                Some(c) => self.operator(c),
            }
        }
    }

    /// Push a free-text / splice segment token for JSX bodies.
    fn push_jsx_text_seg(
        &mut self,
        value: String,
        seg_start: usize,
        from_head: bool,
        end_kind: JsxTextEnd,
    ) {
        let kind = match end_kind {
            JsxTextEnd::CompleteOrTail => {
                if from_head {
                    TokenKind::JsxEmbedComplete(value)
                } else {
                    self.embeds.pop();
                    TokenKind::JsxEmbedTail(value)
                }
            }
            JsxTextEnd::HeadOrMiddle { tag, body_open, raw } => {
                if from_head {
                    self.embeds.push(EmbedState {
                        tag,
                        body_open,
                        brace_depth: 0,
                        raw,
                    });
                    TokenKind::JsxEmbedHead(value)
                } else {
                    if let Some(e) = self.embeds.last_mut() {
                        e.brace_depth = 0;
                    }
                    TokenKind::JsxEmbedMiddle(value)
                }
            }
        };
        self.push_token(kind, seg_start);
    }

    /// Raw body for `script` / `style` (R-JSX-EMBED): free text until `</tag>`,
    /// string/comment-aware; `${` opens a splice.
    fn jsx_raw_body(&mut self, tag: &str, body_open: usize, seg_start: usize, from_head: bool) {
        let close = format!("</{tag}>");
        let mut value = String::new();
        #[derive(Clone, Copy, PartialEq, Eq)]
        enum HostSt {
            Normal,
            Dq,
            Sq,
            Tmpl,
            LineComment,
            BlockComment,
        }
        let mut st = HostSt::Normal;
        let mut tmpl_dollar_depth: u32 = 0;

        loop {
            let rest = &self.text[self.pos..];
            if st == HostSt::Normal {
                if rest.starts_with(&close) {
                    self.push_jsx_text_seg(value, seg_start, from_head, JsxTextEnd::CompleteOrTail);
                    return;
                }
                if rest.starts_with("\\${") {
                    self.pos += 1;
                    value.push('$');
                    self.pos += 1;
                    value.push('{');
                    self.pos += 1;
                    continue;
                }
                if rest.starts_with("${") {
                    self.pos += 2;
                    self.push_jsx_text_seg(
                        value,
                        seg_start,
                        from_head,
                        JsxTextEnd::HeadOrMiddle {
                            tag: tag.to_string(),
                            body_open,
                            raw: true,
                        },
                    );
                    return;
                }
            }

            match self.peek() {
                None => {
                    if !from_head {
                        self.embeds.pop();
                    }
                    self.error(
                        Code::E0011,
                        body_open,
                        self.pos,
                        format!("unclosed `<{tag}>` embed"),
                        Some(format!("add a matching `</{tag}>`").into()),
                    );
                    self.push_jsx_text_seg(value, seg_start, from_head, JsxTextEnd::CompleteOrTail);
                    return;
                }
                Some(c) => match st {
                    HostSt::Normal => match c {
                        '"' => {
                            value.push(c);
                            self.bump();
                            st = HostSt::Dq;
                        }
                        '\'' => {
                            value.push(c);
                            self.bump();
                            st = HostSt::Sq;
                        }
                        '`' => {
                            value.push(c);
                            self.bump();
                            st = HostSt::Tmpl;
                            tmpl_dollar_depth = 0;
                        }
                        '/' if self.peek_at(1) == Some('/') => {
                            value.push('/');
                            self.bump();
                            value.push('/');
                            self.bump();
                            st = HostSt::LineComment;
                        }
                        '/' if self.peek_at(1) == Some('*') => {
                            value.push('/');
                            self.bump();
                            value.push('*');
                            self.bump();
                            st = HostSt::BlockComment;
                        }
                        '\r' if self.peek_at(1) == Some('\n') => {
                            self.bump();
                            self.bump();
                            value.push('\n');
                            self.line_has_content = true;
                            self.line_start = self.pos;
                        }
                        '\r' => self.lone_cr_error(false),
                        '\n' => {
                            value.push('\n');
                            self.bump();
                            self.line_has_content = true;
                            self.line_start = self.pos;
                        }
                        _ => {
                            value.push(c);
                            self.bump();
                        }
                    },
                    HostSt::Dq => match c {
                        '\\' => {
                            value.push('\\');
                            self.bump();
                            if let Some(n) = self.peek() {
                                value.push(n);
                                self.bump();
                            }
                        }
                        '"' => {
                            value.push('"');
                            self.bump();
                            st = HostSt::Normal;
                        }
                        _ => {
                            value.push(c);
                            self.bump();
                        }
                    },
                    HostSt::Sq => match c {
                        '\\' => {
                            value.push('\\');
                            self.bump();
                            if let Some(n) = self.peek() {
                                value.push(n);
                                self.bump();
                            }
                        }
                        '\'' => {
                            value.push('\'');
                            self.bump();
                            st = HostSt::Normal;
                        }
                        _ => {
                            value.push(c);
                            self.bump();
                        }
                    },
                    HostSt::Tmpl => match c {
                        '\\' => {
                            value.push('\\');
                            self.bump();
                            if let Some(n) = self.peek() {
                                value.push(n);
                                self.bump();
                            }
                        }
                        '`' if tmpl_dollar_depth == 0 => {
                            value.push('`');
                            self.bump();
                            st = HostSt::Normal;
                        }
                        '$' if self.peek_at(1) == Some('{') => {
                            value.push('$');
                            self.bump();
                            value.push('{');
                            self.bump();
                            tmpl_dollar_depth = tmpl_dollar_depth.saturating_add(1);
                        }
                        '}' if tmpl_dollar_depth > 0 => {
                            value.push('}');
                            self.bump();
                            tmpl_dollar_depth = tmpl_dollar_depth.saturating_sub(1);
                        }
                        _ => {
                            value.push(c);
                            self.bump();
                        }
                    },
                    HostSt::LineComment => match c {
                        '\n' => {
                            value.push('\n');
                            self.bump();
                            st = HostSt::Normal;
                            self.line_start = self.pos;
                        }
                        '\r' if self.peek_at(1) == Some('\n') => {
                            self.bump();
                            self.bump();
                            value.push('\n');
                            st = HostSt::Normal;
                            self.line_start = self.pos;
                        }
                        _ => {
                            value.push(c);
                            self.bump();
                        }
                    },
                    HostSt::BlockComment => {
                        if c == '*' && self.peek_at(1) == Some('/') {
                            value.push('*');
                            self.bump();
                            value.push('/');
                            self.bump();
                            st = HostSt::Normal;
                        } else {
                            value.push(c);
                            self.bump();
                        }
                    }
                },
            }
        }
    }

    /// Normal JSX body: free text until `</`, nested element, `{expr}`, or `${expr}`.
    ///
    /// Unlike raw embeds, `<` that looks like a tag starts a nested element (not text).
    /// `a < b` with a space after `<` stays text.
    fn jsx_normal_body(&mut self, tag: &str, body_open: usize, seg_start: usize, from_head: bool) {
        let mut value = String::new();
        let mut seg = seg_start;
        // After a Complete/Tail flush mid-body, subsequent text starts a new Complete chain.
        let mut head = from_head;

        loop {
            let rest = &self.text[self.pos..];

            // Close: `</` ends children (fragment closer is `</>`).
            if rest.starts_with("</") {
                if !head {
                    // Splice chain requires a Tail (may be empty).
                    self.push_jsx_text_seg(value, seg, false, JsxTextEnd::CompleteOrTail);
                } else if !value.is_empty() {
                    self.push_jsx_text_seg(value, seg, true, JsxTextEnd::CompleteOrTail);
                }
                // else: empty body — no text token
                return;
            }

            // Literal `\${`
            if rest.starts_with("\\${") {
                self.pos += 1;
                value.push('$');
                self.pos += 1;
                value.push('{');
                self.pos += 1;
                continue;
            }

            // `${` splice (only child-injection syntax; bare `{` is free text)
            if rest.starts_with("${") {
                self.pos += 2;
                self.push_jsx_text_seg(
                    value,
                    seg,
                    head,
                    JsxTextEnd::HeadOrMiddle {
                        tag: tag.to_string(),
                        body_open,
                        raw: false,
                    },
                );
                return;
            }

            // Nested JSX element
            if rest.starts_with('<') && self.peek_jsx_open().is_some() {
                if !head {
                    self.push_jsx_text_seg(value, seg, false, JsxTextEnd::CompleteOrTail);
                } else if !value.is_empty() {
                    self.push_jsx_text_seg(value, seg, true, JsxTextEnd::CompleteOrTail);
                }
                self.lex_jsx_element();
                value = String::new();
                seg = self.pos;
                head = true;
                continue;
            }

            match self.peek() {
                None => {
                    if !head {
                        self.embeds.pop();
                    }
                    self.error(
                        Code::E0011,
                        body_open,
                        self.pos,
                        if tag.is_empty() {
                            "unclosed JSX fragment".into()
                        } else {
                            format!("unclosed `<{tag}>` element")
                        },
                        Some("add a matching closing tag".into()),
                    );
                    self.push_jsx_text_seg(value, seg, head, JsxTextEnd::CompleteOrTail);
                    return;
                }
                Some('\r') if self.peek_at(1) == Some('\n') => {
                    self.bump();
                    self.bump();
                    value.push('\n');
                    self.line_has_content = true;
                    self.line_start = self.pos;
                }
                Some('\r') => self.lone_cr_error(false),
                Some('\n') => {
                    value.push('\n');
                    self.bump();
                    self.line_has_content = true;
                    self.line_start = self.pos;
                }
                Some(c) => {
                    value.push(c);
                    self.bump();
                }
            }
        }
    }

    // ── operators & punctuation (maximal munch, §2.3/§4.3) ─────────────

    fn operator(&mut self, c: char) {
        let start = self.pos;
        match c {
            '(' => self.single(TokenKind::LParen),
            ')' => self.single(TokenKind::RParen),
            '[' => self.single(TokenKind::LBracket),
            ']' => self.single(TokenKind::RBracket),
            ',' => self.single(TokenKind::Comma),
            ':' => self.single(TokenKind::Colon),
            // Dot-family munch order: `...` > `..` > `.` (PLAN.md).
            '.' => {
                if self.starts_with("...") {
                    self.multi(TokenKind::Ellipsis, 3);
                } else if self.starts_with("..") {
                    self.multi(TokenKind::DotDot, 2);
                } else {
                    self.single(TokenKind::Dot);
                }
            }
            '?' => {
                if self.starts_with("?.") {
                    self.multi(TokenKind::QuestionDot, 2);
                } else if self.starts_with("??") {
                    self.multi(TokenKind::QuestionQuestion, 2);
                } else {
                    self.single(TokenKind::Question);
                }
            }
            '|' => {
                if self.starts_with("|?>") {
                    self.multi(TokenKind::PipeQGt, 3);
                } else if self.starts_with("|>") {
                    self.multi(TokenKind::PipeGt, 2);
                } else if self.starts_with("||") {
                    self.multi(TokenKind::PipePipe, 2);
                } else {
                    self.single(TokenKind::Pipe);
                }
            }
            '&' => {
                if self.starts_with("&&") {
                    self.multi(TokenKind::AmpAmp, 2);
                } else {
                    self.bump();
                    self.error(
                        Code::E0001,
                        start,
                        self.pos,
                        "unknown character `&`",
                        Some("logical and is `&&` (§4.3)".into()),
                    );
                }
            }
            '=' => {
                if self.starts_with("==") {
                    self.multi(TokenKind::EqEq, 2);
                } else if self.starts_with("=>") {
                    self.multi(TokenKind::FatArrow, 2);
                } else {
                    self.single(TokenKind::Eq);
                }
            }
            '!' => {
                if self.starts_with("!=") {
                    self.multi(TokenKind::NotEq, 2);
                } else {
                    self.single(TokenKind::Bang);
                }
            }
            '<' => {
                if self.starts_with("<=") {
                    self.multi(TokenKind::Le, 2);
                } else {
                    self.single(TokenKind::Lt);
                }
            }
            '>' => {
                if self.starts_with(">=") {
                    self.multi(TokenKind::Ge, 2);
                } else {
                    self.single(TokenKind::Gt);
                }
            }
            '+' => self.single(TokenKind::Plus),
            '-' => self.single(TokenKind::Minus),
            '*' => self.single(TokenKind::Star),
            '%' => self.single(TokenKind::Percent),
            ';' => {
                self.bump();
                self.error(
                    Code::E0001,
                    start,
                    self.pos,
                    "unknown character `;`",
                    Some("Ono has no semicolons; newlines terminate constructs (§2.4)".into()),
                );
            }
            // The most common TypeScript string habit gets ONE pointed error,
            // not two bare ones with an identifier lexed in between: if a
            // closing `'` appears on the same line, the whole quoted run is
            // consumed and spanned (DECISIONS.md).
            '\'' => {
                self.bump();
                let rest = &self.text[self.pos..];
                let line_len = rest.find(['\n', '\r']).unwrap_or(rest.len());
                if let Some(close) = rest[..line_len].find('\'') {
                    self.pos += close + 1;
                }
                self.error(
                    Code::E0001,
                    start,
                    self.pos,
                    "unknown character `'`",
                    Some("strings use double quotes (§2.3)".into()),
                );
            }
            _ => {
                self.bump();
                // The catch-all rejection path: skip the character and keep
                // lexing so later errors still surface. Control/invisible
                // characters are named, never embedded raw (see
                // char_display).
                self.error(
                    Code::E0001,
                    start,
                    self.pos,
                    format!("unknown character {}", char_display(c)),
                    None,
                );
            }
        }
    }
}

/// §2.4 — the single continuation-token suppression pass: delete each ENTIRE
/// run of consecutive Newline tokens whose next token is a continuation
/// token. Runs matter: blank lines and comment-only lines between pipeline
/// stages produce consecutive Newlines, and deleting only the last would
/// split the construct.
fn suppress_newline_runs(tokens: Vec<Token>) -> Vec<Token> {
    let mut keep = vec![true; tokens.len()];
    let mut i = 0;
    while i < tokens.len() {
        if matches!(tokens[i].kind, TokenKind::Newline) {
            let mut j = i;
            // The trailing Eof token guarantees this terminates in bounds.
            while matches!(tokens[j].kind, TokenKind::Newline) {
                j += 1;
            }
            if tokens[j].kind.is_continuation() {
                for k in keep.iter_mut().take(j).skip(i) {
                    *k = false;
                }
            }
            i = j;
        } else {
            i += 1;
        }
    }
    tokens
        .into_iter()
        .zip(keep)
        .filter_map(|(t, k)| k.then_some(t))
        .collect()
}

/// Display form for a rejected character in a diagnostic message. Control,
/// format, and other invisible characters are never embedded raw — a raw ESC
/// would inject terminal escape sequences into stderr, and NUL or U+200B
/// would yield an invisible, misleading ``unknown character ` ` `` (the
/// lone-CR error at `lone_cr_error` set the U+XXXX precedent). Graphic ASCII
/// stays bare and readable; other graphic characters (`é`, `Δ`) keep their
/// glyph with the codepoint appended.
pub(crate) fn char_display(c: char) -> String {
    if is_invisible(c) {
        format!("U+{:04X}", c as u32)
    } else if c.is_ascii() {
        format!("`{c}`")
    } else {
        format!("`{c}` (U+{:04X})", c as u32)
    }
}

/// Characters of a lexeme shown in a diagnostic MESSAGE before truncation.
const LEXEME_DISPLAY_CHARS: usize = 40;

/// Fixed-prefix truncation for a complete lexeme interpolated into a
/// diagnostic message: the span remains the authoritative pointer to the
/// full text, so a multi-megabyte literal cannot make one message O(span)
/// (the renderer guarantee, diag.rs module header / DECISIONS.md).
pub(crate) fn truncate_lexeme(s: &str) -> String {
    match s.char_indices().nth(LEXEME_DISPLAY_CHARS) {
        Some((i, _)) => format!("{}…", &s[..i]),
        None => s.to_string(),
    }
}

/// camelCase/PascalCase suggestion for a snake_case identifier run; only
/// offered when the conversion is well-formed (§15: hints only when right).
fn camel_hint(text: &str, pascal: bool) -> Option<String> {
    let mut out = String::new();
    for (i, seg) in text.split('_').filter(|s| !s.is_empty()).enumerate() {
        if i == 0 {
            out.push_str(seg);
        } else {
            let mut cs = seg.chars();
            let first = cs.next()?;
            out.push(first.to_ascii_uppercase());
            out.push_str(cs.as_str());
        }
    }
    if out.is_empty() {
        return None;
    }
    if keyword(&out).is_some() {
        // `let_`, `match_`, `true_` would "fix" to a reserved keyword — the
        // suggested edit would not compile, so no hint (§15).
        return None;
    }
    let case = if pascal { "PascalCase" } else { "camelCase" };
    Some(format!("Ono identifiers are {case}: `{out}`"))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::diag::SourceFileInput;
    use crate::token::TokenKind as K;

    fn out(src: &str) -> LexOutput {
        lex(&SourceFile::new(SourceFileInput {
            id: FileId(0),
            name: "test.ono".into(),
            text: src.into(),
        })
        .expect("small test source"))
    }

    /// Token kinds, Eof dropped; asserts zero diagnostics.
    fn kinds_ok(src: &str) -> Vec<K> {
        let o = out(src);
        assert!(
            o.diagnostics().is_empty(),
            "unexpected diagnostics for {src:?}: {:?}",
            o.diagnostics()
        );
        let mut v: Vec<K> = o.tokens().iter().map(|t| t.kind.clone()).collect();
        assert_eq!(v.pop(), Some(K::Eof));
        v
    }

    fn diags(src: &str) -> Vec<Diagnostic> {
        out(src).diagnostics().to_vec()
    }

    fn lower(s: &str) -> K {
        K::LowerIdent(s.into())
    }
    fn upper(s: &str) -> K {
        K::UpperIdent(s.into())
    }

    // ── every token kind used anywhere in the spec (PLAN.md item 4) ────

    #[test]
    // 3.14 is the spec's own §2.3 example Float literal, not an approximation
    // of π.
    #[allow(clippy::approx_constant)]
    fn every_token_kind_lexes() {
        let src = "let function type export import as if else match return produce async await try extern test panic inspect true false void private\n\
                   foo Bar from 42 1_000_000 0xFF 3.14 6.02e23 \"hi\" `t` `a${x}b${y}c` sql`q`\n\
                   ( ) [ ] { } , : _\n\
                   a . b .. c ... d ? e ?. f ?? g | h |> i |?> j || k && l => m == n != o <= p >= q < r > s ! t = u + v - w * x0 / y0 % z0\n";
        let expected = vec![
            K::Let,
            K::Function,
            K::Type,
            K::Export,
            K::Import,
            K::As,
            K::If,
            K::Else,
            K::Match,
            K::Return,
            K::Produce,
            K::Async,
            K::Await,
            K::Try,
            K::Extern,
            K::Test,
            K::Panic,
            K::Inspect,
            K::True,
            K::False,
            K::Void,
            K::Private,
            K::Newline,
            lower("foo"),
            upper("Bar"),
            lower("from"), // contextual — an ordinary identifier at the lexer
            K::Int(42),
            K::Int(1_000_000),
            K::Int(255),
            K::Float(3.14),
            K::Float(6.02e23),
            K::Str("hi".into()),
            K::TemplateComplete("t".into()),
            K::TemplateHead("a".into()),
            lower("x"),
            K::TemplateMiddle("b".into()),
            lower("y"),
            K::TemplateTail("c".into()),
            lower("sql"),
            K::TemplateComplete("q".into()),
            K::Newline,
            K::LParen,
            K::RParen,
            K::LBracket,
            K::RBracket,
            K::LBrace,
            K::RBrace,
            K::Comma,
            K::Colon,
            K::Underscore,
            K::Newline,
            lower("a"),
            K::Dot,
            lower("b"),
            K::DotDot,
            lower("c"),
            K::Ellipsis,
            lower("d"),
            K::Question,
            lower("e"),
            K::QuestionDot,
            lower("f"),
            K::QuestionQuestion,
            lower("g"),
            K::Pipe,
            lower("h"),
            K::PipeGt,
            lower("i"),
            K::PipeQGt,
            lower("j"),
            K::PipePipe,
            lower("k"),
            K::AmpAmp,
            lower("l"),
            K::FatArrow,
            lower("m"),
            K::EqEq,
            lower("n"),
            K::NotEq,
            lower("o"),
            K::Le,
            lower("p"),
            K::Ge,
            lower("q"),
            K::Lt,
            lower("r"),
            K::Gt,
            lower("s"),
            K::Bang,
            lower("t"),
            K::Eq,
            lower("u"),
            K::Plus,
            lower("v"),
            K::Minus,
            lower("w"),
            K::Star,
            lower("x0"),
            K::Slash,
            lower("y0"),
            K::Percent,
            lower("z0"),
            K::Newline,
        ];
        assert_eq!(kinds_ok(src), expected);
    }

    // ── §2.4 continuation rule ─────────────────────────────────────────

    #[test]
    fn leading_pipe_gt_joins() {
        let k = kinds_ok("let names = users\n  |> f\n");
        assert_eq!(
            k,
            vec![
                K::Let,
                lower("names"),
                K::Eq,
                lower("users"),
                K::PipeGt,
                lower("f"),
                K::Newline,
            ]
        );
    }

    #[test]
    fn blank_line_before_pipe_gt_joins() {
        // Whole-run deletion: the blank line's Newline joins too.
        let k = kinds_ok("users\n\n  |> f\n");
        assert_eq!(k, vec![lower("users"), K::PipeGt, lower("f"), K::Newline]);
    }

    #[test]
    fn comment_only_line_before_pipe_gt_joins() {
        let k = kinds_ok("let names = users\n// keep actives\n  |> f\n");
        assert_eq!(
            k,
            vec![
                K::Let,
                lower("names"),
                K::Eq,
                lower("users"),
                K::PipeGt,
                lower("f"),
                K::Newline,
            ]
        );
    }

    #[test]
    fn all_twenty_continuation_tokens_join() {
        // Table-driven over the full §2.4 list (ono-spec.md:158-160) so a
        // typo in the pass's token table cannot hide behind picked examples.
        let toks = [
            "|>", "|?>", ".", "?.", "??", "|", "+", "-", "*", "/", "%", "==", "!=", "<", "<=", ">",
            ">=", "&&", "||", "=>",
        ];
        assert_eq!(toks.len(), 20);
        for t in toks {
            let src = format!("a\n  {t} b\n");
            let o = out(&src);
            assert!(o.diagnostics().is_empty(), "{t}: {:?}", o.diagnostics());
            assert!(
                !matches!(o.tokens()[1].kind, K::Newline),
                "leading `{t}` must join the previous line"
            );
        }
    }

    #[test]
    fn leading_lparen_does_not_join() {
        // §2.4: `let x = f` / `(y)` stays two constructs.
        let k = kinds_ok("let x = f\n(y)\n");
        assert_eq!(
            k,
            vec![
                K::Let,
                lower("x"),
                K::Eq,
                lower("f"),
                K::Newline,
                K::LParen,
                lower("y"),
                K::RParen,
                K::Newline,
            ]
        );
    }

    #[test]
    fn near_miss_tokens_do_not_join() {
        // `..`, `...`, `?` are NOT in §2.4's list.
        for t in ["..", "...", "?"] {
            let src = format!("a\n{t} b\n");
            let o = out(&src);
            assert!(
                matches!(o.tokens()[1].kind, K::Newline),
                "leading `{t}` must NOT join"
            );
        }
    }

    #[test]
    fn trailing_continuation_token_does_not_join() {
        // The other direction of §2.4: the rule keys ONLY off the NEXT
        // line's first token ("A line whose first token is ... Nothing else
        // does", ono-spec.md:158-162). A line that ENDS with a
        // continuation token still terminates — the Newline must survive.
        // Table-driven over the full list, mirroring
        // all_twenty_continuation_tokens_join.
        let toks = [
            "|>", "|?>", ".", "?.", "??", "|", "+", "-", "*", "/", "%", "==", "!=", "<", "<=", ">",
            ">=", "&&", "||", "=>",
        ];
        assert_eq!(toks.len(), 20);
        for t in toks {
            let src = format!("a {t}\nb\n");
            let k = kinds_ok(&src);
            assert!(
                matches!(k[2], K::Newline),
                "trailing `{t}` must NOT suppress the newline: {k:?}"
            );
        }
    }

    // ── Int range (§3.1) ───────────────────────────────────────────────

    #[test]
    fn int_range_edges() {
        assert_eq!(kinds_ok("9007199254740991"), vec![K::Int(9007199254740991)]);
        assert_eq!(diags("9007199254740992")[0].code, Code::E0005);
        // ±(2^53−1) applies to all Int literal forms, hex included.
        assert_eq!(kinds_ok("0x1FFFFFFFFFFFFF"), vec![K::Int(9007199254740991)]);
        assert_eq!(diags("0x20000000000000")[0].code, Code::E0005);
    }

    #[test]
    fn over_length_literals_error_instead_of_wrapping() {
        // A naive accumulator wraps silently in release mode; these must be
        // range errors with no Int token and no panic.
        for src in ["123456789012345678901234567890", "0xFFFFFFFFFFFFFFFFFFFF"] {
            let o = out(src);
            assert_eq!(o.diagnostics().len(), 1, "{src}");
            assert_eq!(o.diagnostics()[0].code, Code::E0005, "{src}");
            assert!(
                !o.tokens().iter().any(|t| matches!(t.kind, K::Int(_))),
                "{src} must not produce an Int token"
            );
        }
    }

    // ── Float forms (§2.3, §3.1) ───────────────────────────────────────

    #[test]
    fn exponent_only_floats() {
        assert_eq!(kinds_ok("1e5"), vec![K::Float(1e5)]);
        assert_eq!(kinds_ok("1e-9"), vec![K::Float(1e-9)]);
        assert_eq!(kinds_ok("1E+5"), vec![K::Float(1e5)]);
    }

    #[test]
    fn float_overflow_to_infinity_rejected() {
        let d = diags("1e999");
        assert_eq!(d[0].code, Code::E0007);
        assert!(d[0].hint.as_deref().unwrap().contains("finite"));
    }

    #[test]
    fn dot_and_exponent_backoff() {
        assert_eq!(kinds_ok("1."), vec![K::Int(1), K::Dot]);
        assert_eq!(kinds_ok("1.foo"), vec![K::Int(1), K::Dot, lower("foo")]);
        assert_eq!(kinds_ok(".5"), vec![K::Dot, K::Int(5)]);
        assert_eq!(kinds_ok("1e"), vec![K::Int(1), lower("e")]);
        assert_eq!(kinds_ok("1e+"), vec![K::Int(1), lower("e"), K::Plus]);
        assert_eq!(kinds_ok("1.."), vec![K::Int(1), K::DotDot]);
    }

    // ── numeric edges (DECISIONS.md) ───────────────────────────────────

    #[test]
    fn underscore_placement() {
        assert_eq!(kinds_ok("1_000_000"), vec![K::Int(1_000_000)]);
        assert_eq!(kinds_ok("0xF_F"), vec![K::Int(255)]);
        assert_eq!(diags("1_")[0].code, Code::E0006);
        assert_eq!(diags("1__0")[0].code, Code::E0006);
    }

    #[test]
    fn hex_case_and_empty_hex() {
        assert_eq!(kinds_ok("0xff"), vec![K::Int(255)]);
        assert_eq!(kinds_ok("0xFF"), vec![K::Int(255)]);
        assert_eq!(kinds_ok("0XFF"), vec![K::Int(255)]);
        assert_eq!(diags("0x")[0].code, Code::E0006);
        // Bare `0x` at EOF or before a space stays a plain E0006.
        let d = diags("0x ");
        assert_eq!(d.len(), 1);
        assert_eq!(d[0].code, Code::E0006);
    }

    #[test]
    fn empty_hex_consumes_the_adjacent_identifier_run() {
        // The adjacency rule (DECISIONS.md) applies to the zero-digit case
        // too: `0xG`/`0xzz` are ONE E0006 spanning the whole lexeme, never an
        // error plus a live identifier token.
        for (src, end) in [("0xG", 3), ("0xzz", 4)] {
            let o = out(src);
            assert_eq!(o.diagnostics().len(), 1, "{src}: {:?}", o.diagnostics());
            assert_eq!(o.diagnostics()[0].code, Code::E0006, "{src}");
            assert_eq!(
                (o.diagnostics()[0].span.start, o.diagnostics()[0].span.end),
                (0, end),
                "{src}"
            );
            assert!(
                !o.tokens()
                    .iter()
                    .any(|t| matches!(t.kind, K::LowerIdent(_) | K::UpperIdent(_))),
                "{src} must not leave a live identifier: {:?}",
                o.tokens()
            );
        }
    }

    #[test]
    fn digit_identifier_adjacency() {
        // The last three start with `e`/`E`-shaped runs: exponent backoff
        // must not disable the adjacency error (only `1e`/`1e+` are exempt).
        for src in [
            "0b101", "0o777", "123abc", "0xFG", "1email", "123eabc", "1.5email",
        ] {
            let d = diags(src);
            assert_eq!(d.len(), 1, "{src}");
            assert_eq!(d[0].code, Code::E0006, "{src}");
        }
        // Pointed hint for JS binary/octal habits.
        for src in ["0b101", "0o777"] {
            assert!(
                diags(src)[0]
                    .hint
                    .as_deref()
                    .unwrap()
                    .contains("binary or octal")
            );
        }
        assert!(diags("123abc")[0].hint.is_none());
        // The e/E exponent backoff is the recorded exception — no error.
        assert!(diags("1e").is_empty());
        assert!(diags("1e+").is_empty());
    }

    #[test]
    fn leading_zero_decimals_rejected() {
        let d = diags("let mode = 0755\n");
        assert_eq!(d.len(), 1);
        assert_eq!(d[0].code, Code::E0006);
        assert!(d[0].message.contains("leading zeros"), "{}", d[0].message);
        assert!(
            d[0].hint.as_deref().unwrap().contains("no octal literals"),
            "{:?}",
            d[0].hint
        );
        // Still-legal forms: a lone `0`, `0.`-floats, `0`-exponents, hex, and
        // leading zeros inside exponent digits.
        assert_eq!(kinds_ok("0"), vec![K::Int(0)]);
        assert_eq!(kinds_ok("0.5"), vec![K::Float(0.5)]);
        assert_eq!(kinds_ok("0e3"), vec![K::Float(0e3)]);
        assert_eq!(kinds_ok("0x1F"), vec![K::Int(0x1F)]);
        assert_eq!(kinds_ok("1e05"), vec![K::Float(1e5)]);
    }

    // ── identifier alphabet (§2.2; DECISIONS.md) ───────────────────────

    #[test]
    fn snake_case_rejected_with_camel_hint() {
        let d = diags("foo_bar");
        assert_eq!(d[0].code, Code::E0010);
        let hint = d[0].hint.as_deref().unwrap();
        assert!(
            hint.contains("camelCase") && hint.contains("fooBar"),
            "{hint}"
        );
    }

    #[test]
    fn camel_hint_never_suggests_a_reserved_keyword() {
        // `let_` → `let`, `match_` → `match`, `true_` → `true`: the "fix"
        // would not compile, so the error stands but the hint is withheld
        // (§15: hints only when the suggested edit compiles).
        for src in ["let_", "match_", "true_"] {
            let d = diags(src);
            assert_eq!(d.len(), 1, "{src}");
            assert_eq!(d[0].code, Code::E0010, "{src}");
            assert_eq!(d[0].hint, None, "{src}: {:?}", d[0].hint);
        }
        // A benign conversion keeps its hint (see also the test above).
        let d = diags("foo_bar");
        assert!(d[0].hint.as_deref().unwrap().contains("fooBar"));
    }

    #[test]
    fn trailing_and_double_underscores_rejected() {
        assert_eq!(diags("x_")[0].code, Code::E0010);
        assert_eq!(diags("__")[0].code, Code::E0010);
        assert_eq!(diags("_foo")[0].code, Code::E0010);
        assert_eq!(diags("_1")[0].code, Code::E0010);
    }

    #[test]
    fn lone_underscore_is_the_wildcard_token() {
        assert_eq!(kinds_ok("_"), vec![K::Underscore]);
    }

    #[test]
    fn non_ascii_letters_are_unknown_characters() {
        let o = out("café");
        assert_eq!(o.diagnostics()[0].code, Code::E0001);
        assert_eq!(o.tokens()[0].kind, lower("caf"));
    }

    // ── templates (§2.3) ───────────────────────────────────────────────

    #[test]
    fn template_with_holes() {
        let k = kinds_ok("`${count} users online`");
        assert_eq!(
            k,
            vec![
                K::TemplateHead("".into()),
                lower("count"),
                K::TemplateTail(" users online".into()),
            ]
        );
    }

    #[test]
    fn hole_free_templates_are_template_complete() {
        assert_eq!(
            kinds_ok("`hello`"),
            vec![K::TemplateComplete("hello".into())]
        );
        assert_eq!(
            kinds_ok("sql`select 1`"),
            vec![lower("sql"), K::TemplateComplete("select 1".into())]
        );
    }

    #[test]
    fn hole_containing_match_braces() {
        // The `}` tokens inside the hole must not end it early.
        let k = kinds_ok("`${match x { Free => \"f\", Pro(_) => \"p\" }}`");
        assert_eq!(
            k,
            vec![
                K::TemplateHead("".into()),
                K::Match,
                lower("x"),
                K::LBrace,
                upper("Free"),
                K::FatArrow,
                K::Str("f".into()),
                K::Comma,
                upper("Pro"),
                K::LParen,
                K::Underscore,
                K::RParen,
                K::FatArrow,
                K::Str("p".into()),
                K::RBrace,
                K::TemplateTail("".into()),
            ]
        );
    }

    #[test]
    fn nested_template_in_hole() {
        let k = kinds_ok("`a${`inner${x}end`}b`");
        assert_eq!(
            k,
            vec![
                K::TemplateHead("a".into()),
                K::TemplateHead("inner".into()),
                lower("x"),
                K::TemplateTail("end".into()),
                K::TemplateTail("b".into()),
            ]
        );
    }

    #[test]
    fn rbrace_inside_string_inside_hole() {
        // Hole depth is counted on lexed tokens, not raw characters.
        let k = kinds_ok("`${f(s: \"}\")}`");
        assert_eq!(
            k,
            vec![
                K::TemplateHead("".into()),
                lower("f"),
                K::LParen,
                lower("s"),
                K::Colon,
                K::Str("}".into()),
                K::RParen,
                K::TemplateTail("".into()),
            ]
        );
    }

    #[test]
    fn rbrace_inside_comment_inside_hole() {
        assert_eq!(
            kinds_ok("`${x // }\n}`"),
            vec![
                K::TemplateHead("".into()),
                lower("x"),
                K::Newline,
                K::TemplateTail("".into()),
            ]
        );
    }

    #[test]
    fn raw_newline_in_template_part_kept_verbatim() {
        assert_eq!(kinds_ok("`a\nb`"), vec![K::TemplateComplete("a\nb".into())]);
    }

    #[test]
    fn crlf_in_template_part_normalized() {
        assert_eq!(
            kinds_ok("`a\r\nb`"),
            vec![K::TemplateComplete("a\nb".into())]
        );
    }

    #[test]
    fn template_escapes() {
        // \` and \$ are template-only escapes; \n works as in strings.
        assert_eq!(
            kinds_ok("`\\`\\$\\n`"),
            vec![K::TemplateComplete("`$\n".into())]
        );
        // An escaped `${` opens no hole.
        assert_eq!(
            kinds_ok("`\\${x}`"),
            vec![K::TemplateComplete("${x}".into())]
        );
        assert_eq!(diags("`\\q`")[0].code, Code::E0003);
    }

    #[test]
    fn bare_dollar_is_literal_template_text() {
        assert_eq!(
            kinds_ok("`a $ b`"),
            vec![K::TemplateComplete("a $ b".into())]
        );
        assert_eq!(kinds_ok("`5$`"), vec![K::TemplateComplete("5$".into())]);
    }

    #[test]
    fn unterminated_template_and_hole() {
        let d = diags("`abc");
        assert_eq!(d[0].code, Code::E0009);
        assert_eq!((d[0].span.start, d[0].span.end), (0, 4));
        let d = diags("`${x");
        assert_eq!(d[0].code, Code::E0009);
    }

    #[test]
    fn eof_in_nested_templates_reports_every_unterminated_template() {
        // Three templates open at EOF: the innermost is reported by the
        // text-scanning path, the outer two by the EOF drain — never fewer
        // E0009s than unterminated templates (law 4).
        let d = diags("`a${`b${`c");
        assert_eq!(d.len(), 3, "{d:?}");
        assert!(d.iter().all(|d| d.code == Code::E0009), "{d:?}");
        // Each names its own opening backtick (offsets 8, 4, 0).
        let mut starts: Vec<u32> = d.iter().map(|d| d.span.start).collect();
        starts.sort_unstable();
        assert_eq!(starts, vec![0, 4, 8]);
        // Four deep: four E0009s.
        let d = diags("`a${`b${`c${`d");
        assert_eq!(d.len(), 4, "{d:?}");
        assert!(d.iter().all(|d| d.code == Code::E0009), "{d:?}");
    }

    // ── maximal munch ──────────────────────────────────────────────────

    #[test]
    fn maximal_munch() {
        assert_eq!(
            kinds_ok("x?.f"),
            vec![lower("x"), K::QuestionDot, lower("f")]
        );
        assert_eq!(
            kinds_ok("a??b"),
            vec![lower("a"), K::QuestionQuestion, lower("b")]
        );
        assert_eq!(kinds_ok("a|?>b"), vec![lower("a"), K::PipeQGt, lower("b")]);
        assert_eq!(kinds_ok("a|>b"), vec![lower("a"), K::PipeGt, lower("b")]);
        assert_eq!(kinds_ok("a||b"), vec![lower("a"), K::PipePipe, lower("b")]);
        // Dot family: `.` vs `..` vs `...`.
        assert_eq!(kinds_ok("..u"), vec![K::DotDot, lower("u")]);
        assert_eq!(kinds_ok("...u"), vec![K::Ellipsis, lower("u")]);
        assert_eq!(kinds_ok(".u"), vec![K::Dot, lower("u")]);
    }

    // ── trivia side-table ──────────────────────────────────────────────

    #[test]
    fn doc_comment_trivia_has_distinct_kind() {
        let o = out("/// the docs\nlet x = 1\n");
        assert_eq!(o.trivia().len(), 1);
        assert_eq!(o.trivia()[0].kind, TriviaKind::DocComment);
        assert_eq!((o.trivia()[0].span.start, o.trivia()[0].span.end), (0, 12));
        let o = out("// plain\nlet x = 1\n");
        assert_eq!(o.trivia()[0].kind, TriviaKind::Comment);
    }

    #[test]
    fn blank_line_run_is_one_entry() {
        // "let a = 1\n" is bytes 0..10; the blank line is 10 with \n at 10.
        let o = out("let a = 1\n\nlet b = 2\n");
        let blanks: Vec<&Trivia> = o
            .trivia
            .iter()
            .filter(|t| t.kind == TriviaKind::BlankLine)
            .collect();
        assert_eq!(blanks.len(), 1);
        assert_eq!((blanks[0].span.start, blanks[0].span.end), (10, 11));

        // A run of two blank lines is still exactly ONE entry.
        let o = out("let a = 1\n\n\nlet b = 2\n");
        let blanks: Vec<&Trivia> = o
            .trivia
            .iter()
            .filter(|t| t.kind == TriviaKind::BlankLine)
            .collect();
        assert_eq!(blanks.len(), 1);
        assert_eq!((blanks[0].span.start, blanks[0].span.end), (10, 12));
    }

    #[test]
    fn comment_then_blank_line_in_source_order() {
        let o = out("// c\n\nlet x = 1\n");
        let kinds: Vec<TriviaKind> = o.trivia().iter().map(|t| t.kind).collect();
        assert_eq!(kinds, vec![TriviaKind::Comment, TriviaKind::BlankLine]);
        assert_eq!((o.trivia()[0].span.start, o.trivia()[0].span.end), (0, 4));
        assert_eq!((o.trivia()[1].span.start, o.trivia()[1].span.end), (5, 6));
    }

    // ── CRLF, BOM, lone \r (DECISIONS.md) ──────────────────────────────

    #[test]
    fn crlf_lexes_identically_to_lf() {
        let k = kinds_ok("a\r\nb");
        assert_eq!(k, vec![lower("a"), K::Newline, lower("b")]);
    }

    #[test]
    fn leading_bom_is_skipped() {
        let k = kinds_ok("\u{FEFF}let x = 1");
        assert_eq!(k[0], K::Let);
    }

    #[test]
    fn lone_cr_is_unknown_character() {
        let d = diags("a \r b");
        assert_eq!(d[0].code, Code::E0001);
        assert!(d[0].message.contains("carriage return"));
    }

    #[test]
    fn lone_cr_inside_string_hints_at_unicode_escape() {
        let o = out("\"a\rb\"");
        assert_eq!(o.diagnostics()[0].code, Code::E0001);
        assert!(
            o.diagnostics()[0]
                .hint
                .as_deref()
                .unwrap()
                .contains("\\u{D}")
        );
        // The stray CR is not silently kept as a payload byte.
        assert_eq!(o.tokens()[0].kind, K::Str("ab".into()));
    }

    // ── negative space: strings & escapes ──────────────────────────────

    #[test]
    fn unterminated_string_at_eof() {
        assert_eq!(diags("\"abc")[0].code, Code::E0002);
    }

    #[test]
    fn mid_file_unterminated_string_does_not_swallow_later_errors() {
        let d = diags("let s = \"abc\nlet t = ;\n");
        assert!(d.iter().any(|d| d.code == Code::E0002));
        assert!(d.iter().any(|d| d.code == Code::E0001), "{d:?}");
    }

    #[test]
    fn unknown_escape() {
        let d = diags("\"a\\qb\"");
        assert_eq!(d[0].code, Code::E0003);
        assert!(d[0].message.contains("\\q"));
    }

    #[test]
    fn bad_unicode_escapes() {
        // One negative test per enumerated case (PLAN.md).
        let cases = [
            ("\"\\u{}\"", "empty"),
            ("\"\\u{41", "unterminated at EOF"),
            ("\"\\u{41\"", "unterminated at closing quote"),
            ("\"\\u{GG}\"", "non-hex digits"),
            ("\"\\u{110000}\"", "value above 0x10FFFF"),
            ("\"\\u{D800}\"", "surrogate"),
        ];
        for (src, what) in cases {
            let d = diags(src);
            assert!(
                d.iter().any(|d| d.code == Code::E0004),
                "{what} ({src}) must be E0004: {d:?}"
            );
        }
        // An absurdly long escape must not overflow the accumulator.
        let d = diags("\"\\u{FFFFFFFFFFFFFFFFFFFFFFFF}\"");
        assert!(d.iter().any(|d| d.code == Code::E0004));
        // Positive: the escape works.
        assert_eq!(kinds_ok("\"\\u{1F600}\""), vec![K::Str("\u{1F600}".into())]);
    }

    #[test]
    fn string_escapes_cooked() {
        assert_eq!(
            kinds_ok(r#""line\nbreak\t\\\"""#),
            vec![K::Str("line\nbreak\t\\\"".into())]
        );
    }

    // ── negative space: comments & unknown characters ──────────────────

    #[test]
    fn block_comment_rejected() {
        let d = diags("/* nope */");
        assert_eq!(d[0].code, Code::E0008);
        assert!(d[0].hint.as_deref().unwrap().contains("//"));
    }

    #[test]
    fn block_comment_body_is_not_lexed_as_code() {
        // ONE pointed E0008 spanning the whole comment — the `§` in the body
        // must not cascade into a bogus unknown-character error, and the
        // body words must not survive as live tokens.
        let src = "/* see §4 for details */";
        let o = out(src);
        assert_eq!(o.diagnostics().len(), 1, "{:?}", o.diagnostics());
        assert_eq!(o.diagnostics()[0].code, Code::E0008);
        assert_eq!(
            (o.diagnostics()[0].span.start, o.diagnostics()[0].span.end),
            (0, src.len() as u32)
        );
        assert_eq!(o.tokens().len(), 1, "{:?}", o.tokens()); // Eof only
        // A closing `*/` on a later line still ends the comment (the user
        // meant it all as a comment), and code after it lexes normally.
        let o = out("/* a\nb */ let x = 1\n");
        assert_eq!(o.diagnostics().len(), 1, "{:?}", o.diagnostics());
        assert_eq!(o.diagnostics()[0].code, Code::E0008);
        assert_eq!(o.tokens()[0].kind, K::Let);
    }

    #[test]
    fn unclosed_block_comment_does_not_swallow_the_rest_of_the_file() {
        // No `*/` anywhere: the error consumes only to end of line, so the
        // real error on line 2 still surfaces.
        let d = diags("/* unclosed\nlet x = ;\n");
        assert!(d.iter().any(|d| d.code == Code::E0008), "{d:?}");
        assert!(d.iter().any(|d| d.code == Code::E0001), "{d:?}");
    }

    #[test]
    fn semicolon_is_unknown_with_pointed_hint() {
        let d = diags(";");
        assert_eq!(d[0].code, Code::E0001);
        assert_eq!((d[0].span.start, d[0].span.end), (0, 1));
        assert!(d[0].hint.as_deref().unwrap().contains("no semicolons"));
    }

    #[test]
    fn at_sign_is_unknown() {
        let d = diags("@");
        assert_eq!(d[0].code, Code::E0001);
        assert_eq!((d[0].span.start, d[0].span.end), (0, 1));
        assert!(d[0].message.contains('@'));
    }

    #[test]
    fn single_quoted_string_is_one_pointed_error() {
        // Closed on the same line: ONE error spanning the whole quoted run.
        let d = diags("let name = 'ana'\n");
        assert_eq!(d.len(), 1, "{d:?}");
        assert_eq!(d[0].code, Code::E0001);
        assert_eq!((d[0].span.start, d[0].span.end), (11, 16));
        assert!(
            d[0].hint.as_deref().unwrap().contains("double quotes"),
            "{:?}",
            d[0].hint
        );
        // Unclosed: only the `'` itself is consumed; still one error.
        let d = diags("let name = 'ana\n");
        assert_eq!(d.len(), 1, "{d:?}");
        assert_eq!((d[0].span.start, d[0].span.end), (11, 12));
        assert!(d[0].hint.as_deref().unwrap().contains("double quotes"));
    }

    #[test]
    fn control_and_invisible_characters_are_named_not_embedded() {
        // ESC must never reach stderr raw (terminal escape injection).
        let d = diags("\u{1b}");
        assert_eq!(d[0].code, Code::E0001);
        assert!(d[0].message.contains("U+001B"), "{}", d[0].message);
        assert!(!d[0].message.contains('\u{1b}'));
        // U+200B is invisible — an embedded one reads as `` (empty).
        let d = diags("a\u{200B}b");
        assert_eq!(d[0].code, Code::E0001);
        assert!(d[0].message.contains("U+200B"), "{}", d[0].message);
        assert!(!d[0].message.contains('\u{200B}'));
        // Unknown escapes get the same treatment.
        let d = diags("\"a\\\u{1b}b\"");
        assert_eq!(d[0].code, Code::E0003);
        assert!(d[0].message.contains("U+001B"), "{}", d[0].message);
        assert!(!d[0].message.contains('\u{1b}'));
        // Non-hex digits in `\u{…}` get the same treatment.
        let d = diags("\"\\u{a\u{1b}Z}\"");
        assert_eq!(d[0].code, Code::E0004);
        assert!(d[0].message.contains("U+001B"), "{}", d[0].message);
        assert!(!d[0].message.contains('\u{1b}'));
        let d = diags("\"\\u{a\u{200B}Z}\"");
        assert_eq!(d[0].code, Code::E0004);
        assert!(d[0].message.contains("U+200B"), "{}", d[0].message);
        assert!(!d[0].message.contains('\u{200B}'));
        // Graphic non-ASCII stays readable, with the codepoint appended.
        let d = diags("Δ");
        assert!(d[0].message.contains('Δ') && d[0].message.contains("U+0394"));
    }

    #[test]
    fn lone_cr_inside_comment_is_reported() {
        let d = diags("// a\rb\nlet x = 1\n");
        assert_eq!(d.len(), 1, "{d:?}");
        assert_eq!(d[0].code, Code::E0001);
        assert!(d[0].message.contains("U+000D"), "{}", d[0].message);
    }

    #[test]
    fn error_only_line_is_not_blank_trivia() {
        // The `;` line produces no token, but it is NOT blank — and the two
        // real blank lines around it must stay two separate runs.
        let o = out("a\n\n;\n\nb\n");
        let blanks: Vec<&Trivia> = o
            .trivia
            .iter()
            .filter(|t| t.kind == TriviaKind::BlankLine)
            .collect();
        assert_eq!(blanks.len(), 2, "{:?}", o.trivia());
        assert_eq!((blanks[0].span.start, blanks[0].span.end), (2, 3));
        assert_eq!((blanks[1].span.start, blanks[1].span.end), (5, 6));
        // A minimal error-only line records no BlankLine at all.
        let o = out("a\n;\nb\n");
        assert!(
            o.trivia().iter().all(|t| t.kind != TriviaKind::BlankLine),
            "{:?}",
            o.trivia()
        );
    }

    #[test]
    fn errors_do_not_stop_the_lexer() {
        // The unknown character is skipped and later tokens still lex.
        let o = out("a ; b");
        let k: Vec<K> = o.tokens().iter().map(|t| t.kind.clone()).collect();
        assert_eq!(k, vec![lower("a"), lower("b"), K::Eof]);
    }

    #[test]
    fn messages_truncate_multi_megabyte_lexemes() {
        // The message shows a fixed prefix plus `…`; the span still covers
        // the full lexeme (renderer guarantee, diag.rs / DECISIONS.md).
        let big_int = "9".repeat(2_000_000);
        let d = diags(&big_int);
        assert_eq!(d[0].code, Code::E0005);
        assert!(d[0].message.len() < 200, "{} bytes", d[0].message.len());
        assert!(d[0].message.contains('…'), "{}", d[0].message);
        assert_eq!(d[0].span.end as usize, big_int.len());
        let big_ident = format!("_{}", "a".repeat(2_000_000));
        let d = diags(&big_ident);
        assert_eq!(d[0].code, Code::E0010);
        assert!(d[0].message.len() < 200, "{} bytes", d[0].message.len());
        let big_adjacent = format!("1x{}", "y".repeat(2_000_000));
        let d = diags(&big_adjacent);
        assert_eq!(d[0].code, Code::E0006);
        assert!(d[0].message.len() < 200, "{} bytes", d[0].message.len());
    }

    #[test]
    fn multi_line_template_span_renders_clamped() {
        // End-to-end: a genuinely multi-line diagnostic span through the
        // renderer (the unterminated-template test above is single-line).
        use crate::diag::SourceFile;
        let src = "`abc\ndef";
        let o = out(src);
        assert_eq!(o.diagnostics()[0].code, Code::E0009);
        let f = SourceFile::new(SourceFileInput {
            id: FileId(0),
            name: "t.ono".into(),
            text: src.into(),
        })
        .expect("small test source");
        let rendered = f.render(&o.diagnostics()[0]);
        assert!(rendered.contains("^^^^"), "{rendered}");
    }

    // ── R-JSX-EMBED: <script>/<style> raw bodies ───────────────────────

    #[test]
    fn jsx_embed_script_free_text_with_js_punctuation() {
        // `;`, `'`, `{`, comparisons — host text, not Ono tokens.
        let k = kinds_ok(
            r#"<script type="module">
const x = { a: 1 };
if (a < b) { boot('ok'); }
</script>"#,
        );
        assert!(
            k.iter().any(|t| matches!(t, K::JsxEmbedComplete(s) if s.contains("const x"))),
            "expected JsxEmbedComplete with JS body, got {k:?}"
        );
        assert!(
            k.iter().any(|t| matches!(t, K::LowerIdent(n) if n == "script")),
            "open tag: {k:?}"
        );
        // No unknown-character diagnostics for `;` / `'`.
        assert!(diags(
            r#"<script type="module">
const x = { a: 1 };
if (a < b) { boot('ok'); }
</script>"#
        )
        .is_empty());
    }

    #[test]
    fn jsx_embed_script_with_splice() {
        let k = kinds_ok("<script>boot(${root});</script>");
        assert_eq!(
            k,
            vec![
                K::Lt,
                lower("script"),
                K::Gt,
                K::JsxEmbedHead("boot(".into()),
                lower("root"),
                K::JsxEmbedTail(");".into()),
                K::Lt,
                K::Slash,
                lower("script"),
                K::Gt,
            ]
        );
    }

    #[test]
    fn jsx_embed_close_tag_inside_string_is_text() {
        let k = kinds_ok(r#"<script>const s = "</script>";ok</script>"#);
        match k.iter().find(|t| matches!(t, K::JsxEmbedComplete(_))) {
            Some(K::JsxEmbedComplete(s)) => {
                assert!(s.contains(r#"</script>"#), "body should keep quoted closer: {s:?}");
                assert!(s.contains("ok"), "{s:?}");
            }
            other => panic!("expected complete body, got {other:?} in {k:?}"),
        }
    }

    #[test]
    fn jsx_embed_style_and_self_closing_script() {
        let k = kinds_ok(r#"<style>.x{color:red}</style><script src="x.js" />"#);
        assert!(k.iter().any(|t| matches!(t, K::JsxEmbedComplete(s) if s.contains("color"))));
        // Self-closing has no embed body token.
        let script_idx = k
            .iter()
            .position(|t| matches!(t, K::LowerIdent(n) if n == "script"))
            .expect("script");
        assert!(
            !k[script_idx..].iter().any(|t| matches!(
                t,
                K::JsxEmbedComplete(_) | K::JsxEmbedHead(_) | K::JsxEmbedTail(_)
            )),
            "self-closing script must not emit embed body: {k:?}"
        );
    }

    #[test]
    fn jsx_embed_escaped_splice_is_literal() {
        let k = kinds_ok(r#"<script>const s = "\${x}";</script>"#);
        match k.iter().find(|t| matches!(t, K::JsxEmbedComplete(_))) {
            Some(K::JsxEmbedComplete(s)) => {
                assert!(s.contains("${x}"), "literal ${{ after escape: {s:?}");
            }
            other => panic!("expected complete body, got {other:?}"),
        }
    }

    #[test]
    fn jsx_normal_free_text_and_splice() {
        let k = kinds_ok(r#"<p>Hello ${name}!</p>"#);
        assert_eq!(
            k,
            vec![
                K::Lt,
                lower("p"),
                K::Gt,
                K::JsxEmbedHead("Hello ".into()),
                lower("name"),
                K::JsxEmbedTail("!".into()),
                K::Lt,
                K::Slash,
                lower("p"),
                K::Gt,
            ]
        );
    }

    #[test]
    fn jsx_normal_nested_and_splice() {
        let k = kinds_ok(r#"<li><span class="t">${x}</span></li>"#);
        assert!(k.iter().any(|t| matches!(t, K::LowerIdent(n) if n == "span")));
        assert!(k.iter().any(|t| matches!(t, K::LowerIdent(n) if n == "x")));
        assert!(diags(r#"<li><span class="t">${x}</span></li>"#).is_empty());
    }

    #[test]
    fn jsx_rejects_bare_brace_child_as_injection() {
        // Bare `{x}` is free text (or a hard error at parse), not a child hole.
        // `${x}` is the only injection form for children.
        let d = diags(r#"function f(x: String): void { return <p>{x}</p> }"#);
        // Either lex-clean with free-text body `{x}` as literal text, or parse later.
        // Must not treat as old hole — if only free text, no diag at lex; parse ok with text "{x}".
        let _ = d;
        let k = kinds_ok(r#"<p>{x}</p>"#);
        assert!(
            k.iter().any(|t| matches!(t, K::JsxEmbedComplete(s) if s.contains('{'))),
            "bare braces should be free text, not a hole: {k:?}"
        );
    }

    #[test]
    fn jsx_does_not_steal_type_args() {
        assert!(diags("let x: List<Int> = y\n").is_empty() || {
            // May fail typecheck later; must not be "unclosed JSX".
            !diags("let x: List<Int> = y\n")
                .iter()
                .any(|d| d.message.contains("unclosed") && d.message.contains("List"))
        });
        let d = diags("type Box<> = Int\n");
        assert!(
            d.iter().all(|e| !e.message.contains("JSX fragment")),
            "empty type args must not be a fragment: {d:?}"
        );
    }

    #[test]
    fn jsx_span_with_class_and_splice() {
        let src = r#"<span class="mark">${mark}</span>"#;
        let d = diags(src);
        assert!(d.is_empty(), "unexpected diags: {d:?}");
        let k = kinds_ok(src);
        assert!(
            k.iter().any(|t| matches!(t, K::JsxEmbedHead(_))),
            "kinds: {k:?}"
        );
        assert!(
            k.iter().any(|t| matches!(t, K::LowerIdent(n) if n == "mark")),
            "kinds: {k:?}"
        );
        assert!(
            k.iter().any(|t| matches!(t, K::JsxEmbedTail(_))),
            "kinds: {k:?}"
        );
    }

    #[test]
    fn jsx_li_multiline_nested_splices() {
        let src = r#"
return <li class={cls} data-id={idStr}>
    <span class="mark">${mark}</span>
    <span class="title">${todo.title}</span>
  </li>
"#;
        let d = diags(src);
        assert!(d.is_empty(), "unexpected diags: {d:?}");
    }
}
