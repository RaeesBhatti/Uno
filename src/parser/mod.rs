//! The Ono parser (M2) — recursive descent + Pratt expressions.
//!
//! T1–T3: cursor, modes, recovery, imports, types, extern, patterns.
//! T4: Pratt expression core (operators, calls, simple primaries).
//! T5: records-vs-blocks, blocks, if, match, templates.

use crate::ast::{
    DocLine, Import, ImportItem, ImportKind, LowerName, Module, StringLit, UpperName,
};
use crate::diag::{Code, Diagnostic, SourceFile, Span, is_invisible};
use crate::lexer::{
    ExactSourceOrigin, LexOutput, ParseOriginMismatch, Trivia, TriviaKind, char_display,
    truncate_lexeme,
};
use crate::token::{Token, TokenKind};
use std::num::NonZeroU64;

mod decl;
mod expr;
mod pat;

/// Why `parse` refused a lexer product (R-M2-21 / R-M3-14).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[non_exhaustive]
pub enum ParseInputErrorKind {
    LexDiagnosticsPresent,
    SourceOriginMismatch,
}

#[derive(Debug)]
enum ParseInputErrorCause {
    LexDiagnosticsPresent,
    SourceOriginMismatch(ParseOriginMismatch),
}

/// Typed refusal of a dirty or foreign lexer product. Owns the rejected
/// `LexOutput` for inspectable evidence.
pub struct ParseInputError {
    cause: ParseInputErrorCause,
    lexed: LexOutput,
}

impl std::fmt::Debug for ParseInputError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("ParseInputError")
            .field("cause", &self.cause)
            .field("lexed_diagnostics", &self.lexed.diagnostics().len())
            .finish_non_exhaustive()
    }
}

impl ParseInputError {
    pub fn kind(&self) -> ParseInputErrorKind {
        match self.cause {
            ParseInputErrorCause::LexDiagnosticsPresent => {
                ParseInputErrorKind::LexDiagnosticsPresent
            }
            ParseInputErrorCause::SourceOriginMismatch(_) => {
                ParseInputErrorKind::SourceOriginMismatch
            }
        }
    }

    pub fn lexed(&self) -> &LexOutput {
        &self.lexed
    }
}

impl std::fmt::Display for ParseInputError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match &self.cause {
            ParseInputErrorCause::LexDiagnosticsPresent => {
                write!(f, "parse refused: lexer diagnostics are present")
            }
            ParseInputErrorCause::SourceOriginMismatch(m) => {
                write!(f, "parse refused: source origin mismatch ({m:?})")
            }
        }
    }
}

impl std::error::Error for ParseInputError {}

/// Result of parsing one file. `trivia` is the lexer's table with attached
/// doc runs REMOVED (ownership rule, DECISIONS.md — one copy ever).
/// Indivisible private product (R-M3-14).
///
/// ```compile_fail
/// use ono::diag::{FileId, SourceFile, SourceFileInput};
/// use ono::lexer;
/// use ono::parser;
/// let file = SourceFile::new(SourceFileInput {
///     id: FileId(0),
///     name: "t.ono".into(),
///     text: "let x = 1\n".into(),
/// }).unwrap();
/// let lexed = lexer::lex(&file);
/// let mut parsed = parser::parse(&file, lexed).unwrap();
/// parsed.module().decls.clear();
/// ```
pub struct ParseOutput {
    module: Module,
    trivia: Vec<Trivia>,
    diagnostics: Vec<Diagnostic>,
    origin: ExactSourceOrigin,
    /// Parenthesized groups erased from AST kind (span still covers parens).
    /// Formatter retains groups named by trivia or required for Skip (R-M3-9).
    paren_group_spans: std::collections::HashSet<(u32, u32)>,
}

impl ParseOutput {
    pub fn module(&self) -> &Module {
        &self.module
    }

    pub fn trivia(&self) -> &[Trivia] {
        &self.trivia
    }

    pub fn diagnostics(&self) -> &[Diagnostic] {
        &self.diagnostics
    }

    /// Spans of `(…)` groups whose parens were erased from the AST kind.
    pub(crate) fn paren_group_spans(&self) -> &std::collections::HashSet<(u32, u32)> {
        &self.paren_group_spans
    }

    pub(crate) fn verify_source_origin(
        &self,
        file: &SourceFile,
    ) -> Result<(), ParseOriginMismatch> {
        self.origin.matches_file(file)
    }

    #[allow(dead_code)]
    pub(crate) fn origin(&self) -> &ExactSourceOrigin {
        &self.origin
    }
}

/// Phase gate (R-M2-21 / R-M3-14): accepts only a clean `LexOutput` whose
/// exact origin matches `file`. Dirty or mismatched inputs return
/// `ParseInputError` — never panic, never construct `ParseOutput`.
///
/// Stack: inputs at the R-M2-18 depth limit (500) can require ~64 MiB of
/// stack in debug builds; run parse() on a dedicated large-stack thread as
/// src/main.rs does. See DECISIONS.md R-M2-18.
pub fn parse(file: &SourceFile, lexed: LexOutput) -> Result<ParseOutput, ParseInputError> {
    if !lexed.diagnostics().is_empty() {
        return Err(ParseInputError {
            cause: ParseInputErrorCause::LexDiagnosticsPresent,
            lexed,
        });
    }
    if let Err(mismatch) = lexed.origin().matches_file(file) {
        return Err(ParseInputError {
            cause: ParseInputErrorCause::SourceOriginMismatch(mismatch),
            lexed,
        });
    }

    let (tokens, trivia, _diags, origin) = lexed.into_parts();
    let mut p = Parser::from_parts(file, tokens, trivia);
    let module = p.module();
    // Compact tombstoned attached docs once (R-M2-15/23 ownership). Deferred
    // so a future path can restore a run when a declaration fails to parse.
    p.compact_attached_trivia();
    Ok(ParseOutput {
        module,
        trivia: p.trivia,
        diagnostics: p.diags,
        origin,
        paren_group_spans: p.paren_group_spans,
    })
}

// ─────────────────────────── internal state ───────────────────────────

/// R-M2-18 shared nesting limit: recursive `with_depth` frames and iterative
/// left-nesting links (postfix + infix) share this budget so E0024 fires
/// before any stack limit.
const MAX_NESTING_DEPTH: u32 = 500;

/// First-content-of-line DocComment, precomputed once at parser construction.
/// Sorted by line (and span). Attachment walks this index with a monotone
/// cursor — never rescans the full trivia/token tables per declaration.
struct DocAttachEntry {
    line: NonZeroU64,
    span: Span,
}

struct Parser<'a> {
    file: &'a SourceFile,
    tokens: Vec<Token>,
    /// For each raw token index that is a delimiter opener (`(`, `[`, `{`,
    /// TemplateHead), the raw index of the closer that brings the pure depth
    /// counter back to 0 — kind-agnostic, matching the old `looks_like_lambda`
    /// scan. `None` if never closed (or not an opener). Built once in `new`.
    delim_match: Vec<Option<usize>>,
    pos: usize,
    modes: Vec<NewlineMode>,
    depth: u32,
    delim_depth: u32,
    in_guard: bool,
    /// When true, the next primary is the root of a lambda body: a
    /// parenthesized record group there is the mandatory clarity boundary
    /// and aliases the record's one R-M2-18 depth unit (R-M3-9). Cleared on
    /// first primary so ordinary nested `({})` groups still count.
    lambda_body_root: bool,
    trivia: Vec<Trivia>,
    /// Indices into `trivia` of DocComments attached via `take_doc_run`
    /// (R-M2-15/23). Tombstoned until `compact_attached_trivia` at end of
    /// parse — deferred so removal is O(n) total and reversible on Abort
    /// (R-M2-39: truncate back to a mark so the run stays unattached in
    /// trivia rather than vanishing with a discarded Decl).
    attached_trivia: Vec<usize>,
    /// Precomputed first-content DocComment entries (see `build_doc_index`).
    doc_index: Vec<DocAttachEntry>,
    /// Monotone cursor into `doc_index`: entries before this are no longer
    /// attachable (already attached or passed by a later declaration).
    doc_cursor: usize,
    diags: Vec<Diagnostic>,
    /// Spans of parenthesized groups (`(…)`) whose outer parens were erased
    /// from the AST kind (kind is the inner expression; span still covers
    /// the parens). Used so template-tag fold and pipe-stage validation can
    /// reject parenthesized forms without an AST paren node (AST frozen M1).
    paren_group_spans: std::collections::HashSet<(u32, u32)>,
}

/// Kind-agnostic delimiter-match table: for each opener index, the closer
/// index that brings a pure depth counter back to 0 (same semantics as the
/// former linear scan in `looks_like_lambda`). Openers still open at EOF
/// remain `None`. Closer/opener kinds are not required to match — this
/// reproduces the depth counter, not a bracket validator.
fn build_delim_match(tokens: &[Token]) -> Vec<Option<usize>> {
    let mut delim_match = vec![None; tokens.len()];
    let mut stack: Vec<usize> = Vec::new();
    for (i, tok) in tokens.iter().enumerate() {
        match &tok.kind {
            TokenKind::LParen
            | TokenKind::LBracket
            | TokenKind::LBrace
            | TokenKind::TemplateHead(_)
            | TokenKind::JsxEmbedHead(_) => {
                stack.push(i);
            }
            TokenKind::RParen
            | TokenKind::RBracket
            | TokenKind::RBrace
            | TokenKind::TemplateTail(_)
            | TokenKind::JsxEmbedTail(_) => {
                if let Some(opener) = stack.pop() {
                    delim_match[opener] = Some(i);
                }
            }
            // TemplateMiddle / JsxEmbedMiddle are neutral (net 0 depth).
            _ => {}
        }
    }
    delim_match
}

/// Build the attachable-doc index in one linear pass over tokens and trivia.
///
/// A DocComment is first-content-of-line iff no non-Newline/non-Eof token
/// begins on the same line. Tokens and trivia are both span-sorted.
fn build_doc_index(file: &SourceFile, tokens: &[Token], trivia: &[Trivia]) -> Vec<DocAttachEntry> {
    // Lines on which some non-Newline/non-Eof token starts (sorted, unique).
    let mut content_lines: Vec<NonZeroU64> = Vec::new();
    for tok in tokens {
        if matches!(tok.kind, TokenKind::Newline | TokenKind::Eof) {
            continue;
        }
        // line_of: binary search only — avoid O(line-length) column counts
        // that made single-line files quadratic in token count.
        let line = file.line_of(tok.span.start);
        if content_lines.last().copied() != Some(line) {
            content_lines.push(line);
        }
    }

    let mut index = Vec::new();
    for t in trivia {
        if t.kind != TriviaKind::DocComment {
            continue;
        }
        let line = file.line_of(t.span.start);
        if content_lines.binary_search(&line).is_ok() {
            // Some token other than Newline/Eof begins on this line.
            continue;
        }
        index.push(DocAttachEntry { line, span: t.span });
    }
    index
}

enum NewlineMode {
    Skip,
    Keep,
}

/// A diagnostic was already recorded; unwind to the nearest recovery point.
struct Abort;
type PResult<T> = Result<T, Abort>;

// ─────────────────────────── cursor / infra ───────────────────────────

impl<'a> Parser<'a> {
    /// Construct a parser over a clean lex output. Precomputes the doc-attach
    /// index once so per-declaration attachment is O(run + log n), and a
    /// kind-agnostic delimiter-match table for O(1) `looks_like_lambda`.
    pub(super) fn from_parts(
        file: &'a SourceFile,
        tokens: Vec<Token>,
        trivia: Vec<Trivia>,
    ) -> Self {
        let doc_index = build_doc_index(file, &tokens, &trivia);
        let delim_match = build_delim_match(&tokens);
        Parser {
            file,
            tokens,
            delim_match,
            pos: 0,
            modes: vec![NewlineMode::Keep],
            depth: 0,
            delim_depth: 0,
            in_guard: false,
            lambda_body_root: false,
            trivia,
            attached_trivia: Vec::new(),
            doc_index,
            doc_cursor: 0,
            diags: Vec::new(),
            paren_group_spans: std::collections::HashSet::new(),
        }
    }

    /// Test/fragment helper: lex-clean product only; panics on dirty input.
    #[cfg(test)]
    pub(super) fn new(file: &'a SourceFile, lexed: LexOutput) -> Self {
        assert!(
            lexed.diagnostics().is_empty(),
            "Parser::new requires a clean LexOutput"
        );
        lexed
            .origin()
            .matches_file(file)
            .expect("Parser::new requires matching source origin");
        let (tokens, trivia, _, _) = lexed.into_parts();
        Self::from_parts(file, tokens, trivia)
    }

    /// True when `span` is exactly a parenthesized group produced by
    /// `paren_group_or_lambda` (parens erased from kind; span still covers them).
    pub(super) fn is_parenthesized(&self, span: Span) -> bool {
        self.paren_group_spans.contains(&(span.start, span.end))
    }

    fn mode(&self) -> &NewlineMode {
        self.modes
            .last()
            .expect("mode stack is seeded with Keep and never fully emptied")
    }

    fn skipping_newlines(&self) -> bool {
        matches!(self.mode(), NewlineMode::Skip)
    }

    /// Mode-aware peek: in Skip mode, Newline tokens are invisible.
    fn peek(&self) -> &Token {
        self.nth(0)
    }

    /// Mode-aware lookahead by index (0 = peek).
    fn nth(&self, n: usize) -> &Token {
        let skip = self.skipping_newlines();
        let mut i = self.pos;
        let mut remaining = n;
        loop {
            let tok = match self.tokens.get(i) {
                Some(t) => t,
                None => self
                    .tokens
                    .last()
                    .expect("token stream always ends with Eof (lexer invariant)"),
            };
            if skip && matches!(tok.kind, TokenKind::Newline) {
                // Newlines are depth-neutral; advance the scan index only.
                if i + 1 < self.tokens.len() {
                    i += 1;
                    continue;
                }
                // Should not happen: stream ends with Eof, not Newline.
                return tok;
            }
            if remaining == 0 {
                return tok;
            }
            if matches!(tok.kind, TokenKind::Eof) {
                return tok;
            }
            remaining -= 1;
            i += 1;
        }
    }

    /// Mode-aware consume: advances over exactly the token `peek` would
    /// return, maintaining `delim_depth`. Saturates at Eof.
    fn bump(&mut self) -> Token {
        // Skip-mode Newlines are depth-neutral — advance past them first so
        // peek and bump never disagree.
        if self.skipping_newlines() {
            while self.pos < self.tokens.len()
                && matches!(self.tokens[self.pos].kind, TokenKind::Newline)
            {
                // Never advance past the final Eof.
                if self.pos + 1 >= self.tokens.len() {
                    break;
                }
                self.pos += 1;
            }
        }

        let tok = self.tokens[self.pos].clone();
        if matches!(tok.kind, TokenKind::Eof) {
            // Saturate: never advance past Eof.
            return tok;
        }
        self.pos += 1;
        self.adjust_delim_depth(&tok.kind);
        tok
    }

    fn adjust_delim_depth(&mut self, kind: &TokenKind) {
        match kind {
            TokenKind::LParen | TokenKind::LBracket | TokenKind::LBrace => {
                self.delim_depth = self.delim_depth.saturating_add(1);
            }
            TokenKind::RParen | TokenKind::RBracket | TokenKind::RBrace => {
                self.delim_depth = self.delim_depth.saturating_sub(1);
            }
            TokenKind::TemplateHead(_) | TokenKind::JsxEmbedHead(_) => {
                self.delim_depth = self.delim_depth.saturating_add(1);
            }
            TokenKind::TemplateTail(_) | TokenKind::JsxEmbedTail(_) => {
                self.delim_depth = self.delim_depth.saturating_sub(1);
            }
            TokenKind::TemplateMiddle(_) | TokenKind::JsxEmbedMiddle(_) => {
                // net 0: closes one hole, opens the next
            }
            TokenKind::TemplateComplete(_) | TokenKind::JsxEmbedComplete(_) => {
                // no hole
            }
            _ => {}
        }
    }

    /// True when the current (mode-aware) token is a closer that would take
    /// `delim_depth` below `entry` if consumed. Closers: `)` `]` `}` and
    /// TemplateTail. Checked against absolute depth (entry-depth rule).
    fn is_enclosing_closer(&self, entry: u32) -> bool {
        self.delim_depth == entry && is_closer_kind(&self.peek().kind)
    }

    /// Punctuation/keyword kinds only (no payload).
    fn eat(&mut self, kind: &TokenKind) -> bool {
        if kind_eq_payload_free(&self.peek().kind, kind) {
            self.bump();
            true
        } else {
            false
        }
    }

    /// Punctuation/keyword kinds only (no payload).
    fn expect(&mut self, kind: &TokenKind, ctx: &str) -> PResult<Token> {
        if kind_eq_payload_free(&self.peek().kind, kind) {
            Ok(self.bump())
        } else {
            let found = describe_kind(&self.peek().kind);
            let expected = describe_kind(kind);
            let span = self.peek().span;
            Err(self.error(
                Code::E0011,
                span,
                format!("expected {expected} {ctx}, found {found}"),
                None,
            ))
        }
    }

    fn expect_lower(&mut self, ctx: &str) -> PResult<LowerName> {
        match &self.peek().kind {
            TokenKind::LowerIdent(name) => {
                let name = name.clone();
                let span = self.peek().span;
                self.bump();
                Ok(LowerName { name, span })
            }
            other => {
                let found = describe_kind(other);
                let span = self.peek().span;
                Err(self.error(
                    Code::E0011,
                    span,
                    format!("expected a lowercase name {ctx}, found {found}"),
                    None,
                ))
            }
        }
    }

    fn expect_upper(&mut self, ctx: &str) -> PResult<UpperName> {
        match &self.peek().kind {
            TokenKind::UpperIdent(name) => {
                let name = name.clone();
                let span = self.peek().span;
                self.bump();
                Ok(UpperName { name, span })
            }
            other => {
                let found = describe_kind(other);
                let span = self.peek().span;
                Err(self.error(
                    Code::E0011,
                    span,
                    format!("expected an uppercase name {ctx}, found {found}"),
                    None,
                ))
            }
        }
    }

    fn expect_string(&mut self, ctx: &str) -> PResult<StringLit> {
        match &self.peek().kind {
            TokenKind::Str(value) => {
                let value = value.clone();
                let span = self.peek().span;
                self.bump();
                Ok(StringLit { value, span })
            }
            other => {
                let found = describe_kind(other);
                let span = self.peek().span;
                Err(self.error(
                    Code::E0011,
                    span,
                    format!("expected a string literal {ctx}, found {found}"),
                    None,
                ))
            }
        }
    }

    fn with_mode<T>(&mut self, m: NewlineMode, f: impl FnOnce(&mut Self) -> T) -> T {
        self.modes.push(m);
        // R-M2-29: every delimiter/hole open pushes a mode, so with_mode is
        // the single carrier for saving/clearing/restoring in_guard.
        let saved_guard = self.in_guard;
        self.in_guard = false;
        let result = f(self);
        self.in_guard = saved_guard;
        self.modes.pop();
        result
    }

    /// R-M2-18: increment, check limit (→ E0024 Abort), run f, decrement
    /// on BOTH Ok and Err paths.
    fn with_depth<T>(&mut self, span: Span, f: impl FnOnce(&mut Self) -> PResult<T>) -> PResult<T> {
        self.depth += 1;
        if self.depth > MAX_NESTING_DEPTH {
            let abort = self.error(
                Code::E0024,
                span,
                "nesting too deep".into(),
                Some(format!(
                    "the parser limits nesting depth to {MAX_NESTING_DEPTH}"
                )),
            );
            self.depth -= 1;
            return Err(abort);
        }
        let result = f(self);
        self.depth -= 1;
        result
    }

    fn error(&mut self, code: Code, span: Span, msg: String, hint: Option<String>) -> Abort {
        self.diags.push(Diagnostic {
            code,
            span,
            message: msg,
            hint,
        });
        Abort
    }

    fn report(&mut self, code: Code, span: Span, msg: String, hint: Option<String>) {
        self.diags.push(Diagnostic {
            code,
            span,
            message: msg,
            hint,
        });
    }

    // ─────────────────────────── recovery ───────────────────────────

    /// Module-level recovery. `entry` = `delim_depth` recorded at decl entry.
    ///
    /// Progress invariant — ordered pre-consume exceptions, then a forced
    /// initial consume, then a scan loop:
    /// 1. Eof — return.
    /// 2. Enclosing closer (would take depth below `entry`) — leave unconsumed.
    /// 3. **R-M2-36:** line-start decl keyword at depth **strictly greater**
    ///    than `entry` — leave unconsumed for the module loop. An unmatched
    ///    open (`(`/`[`/`{`/TemplateHead) holds depth above entry; a following
    ///    line-start decl is almost certainly a new declaration, not part of
    ///    the open. Safety: the module loop recaptures `entry = self.delim_depth`
    ///    every iteration, so if it errors again at this same token without
    ///    consuming it (e.g. E0012 mid-file import, E0013), the new entry
    ///    equals the current depth, this strict `>` exception cannot fire, and
    ///    the forced initial consume guarantees progress — no infinite loop.
    /// 4. Forced initial consume (progress if the error sat on a sync target).
    ///
    /// Scan loop sync points (token left unconsumed):
    /// - Enclosing closer (same as above).
    /// - **R-M2-36:** line-start decl keyword at depth **≥** `entry` (at or
    ///   above entry: above means an unmatched open swallowed intervening
    ///   text; the next decl keyword is still a sync point). "Line-start" in
    ///   the loop = the token just consumed was a Newline.
    fn sync_decl(&mut self, entry: u32) {
        // Progress invariant — ordered exceptions BEFORE forced consume.
        if matches!(self.peek().kind, TokenKind::Eof) {
            return;
        }
        if self.is_enclosing_closer(entry) {
            return;
        }
        // R-M2-36: line-start decl keyword at depth strictly above entry —
        // leave unconsumed for the module loop. Safety: module loop recaptures
        // `entry = self.delim_depth` every iteration, so a re-error at this
        // same token sets entry == depth, the strict `>` cannot fire, and the
        // forced initial consume below guarantees progress (no infinite loop).
        if self.delim_depth > entry && self.peek_is_line_start_decl_keyword() {
            return;
        }
        // Forced initial consume: a parse error at a sync-target token must
        // not re-enter the loop at the same position.
        let first = self.bump();
        let mut prev_was_newline = matches!(first.kind, TokenKind::Newline);

        loop {
            if matches!(self.peek().kind, TokenKind::Eof) {
                return;
            }
            if self.is_enclosing_closer(entry) {
                return;
            }
            // R-M2-36: line-start decl keyword at OR ABOVE entry depth, left
            // unconsumed. "Line-start" = the token consumed immediately before
            // it was a Newline. Depth above entry means an unmatched open
            // swallowed intervening text; the user almost certainly started a
            // new declaration.
            if self.delim_depth >= entry && prev_was_newline && is_decl_keyword(&self.peek().kind) {
                return;
            }
            let tok = self.bump();
            prev_was_newline = matches!(tok.kind, TokenKind::Newline);
        }
    }

    /// True when the mode-aware peek token is a declaration keyword and the
    /// raw token immediately before it in `self.tokens` is a Newline
    /// (R-M2-36 line-start check for the pre-consume sync exception).
    ///
    /// Raw index of peek mirrors `raw_pos_of_peek` in expr.rs (Skip-mode
    /// Newlines are not visible to `peek`, so the index may sit past them).
    fn peek_is_line_start_decl_keyword(&self) -> bool {
        if !is_decl_keyword(&self.peek().kind) {
            return false;
        }
        let mut raw = self.pos;
        if self.skipping_newlines() {
            while raw < self.tokens.len() && matches!(self.tokens[raw].kind, TokenKind::Newline) {
                if raw + 1 >= self.tokens.len() {
                    break;
                }
                raw += 1;
            }
        }
        raw > 0 && matches!(self.tokens[raw - 1].kind, TokenKind::Newline)
    }

    /// Block-level recovery. `entry` = `delim_depth` recorded at item entry.
    ///
    /// Progress invariant: always advances the cursor unless peek is Eof or
    /// the block's own `}` at entry depth. Ordered pre-consume exceptions:
    /// 1. Eof — return.
    /// 2. Newline at entry depth — consume only it (item separator), return.
    /// 3. RBrace at entry depth — leave unconsumed (block loop exits on it).
    /// 4. Any other closer at entry depth (stray `)`/`]`) — force one bump so
    ///    the block loop cannot re-enter at the same position forever.
    fn sync_block_item(&mut self, entry: u32) {
        if matches!(self.peek().kind, TokenKind::Eof) {
            return;
        }
        // Item separator: consume only the Newline so the next item is preserved.
        if self.delim_depth == entry && matches!(self.peek().kind, TokenKind::Newline) {
            self.bump();
            return;
        }
        // Block's own closer — leave unconsumed.
        if self.delim_depth == entry && matches!(self.peek().kind, TokenKind::RBrace) {
            return;
        }
        // Stray enclosing closer (`)`/`]`/TemplateTail) at entry depth: the
        // block's only real exit is its own `}`. Consume the stray token so
        // recovery makes progress (mirrors `sync_decl_module`).
        if self.is_enclosing_closer(entry) {
            self.bump();
            return;
        }
        self.bump();

        loop {
            if matches!(self.peek().kind, TokenKind::Eof) {
                return;
            }
            if self.is_enclosing_closer(entry) {
                return;
            }
            if self.delim_depth == entry {
                // Newline at entry depth — CONSUMED (item separator).
                if matches!(self.peek().kind, TokenKind::Newline) {
                    self.bump();
                    return;
                }
                // Block's closing `}` at entry depth — left unconsumed.
                if matches!(self.peek().kind, TokenKind::RBrace) {
                    return;
                }
            }
            self.bump();
        }
    }

    // ─────────────────────────── doc attachment ───────────────────────────

    /// Attach the maximal run of DocComment trivia immediately preceding
    /// `decl_start` (§1.7 / R-M2-15/19/23). Attached entries are tombstoned
    /// in `attached_trivia` and compacted out of `self.trivia` once at end
    /// of parse (ownership rule) — callers must truncate `attached_trivia`
    /// on Abort so the run is not lost with a discarded Decl (R-M2-39 /
    /// R-M2-15). Uses the precomputed `doc_index` — O(run · log n) per call,
    /// O(n) compact total.
    fn take_doc_run(&mut self, decl_start: Span) -> Vec<DocLine> {
        let decl_line = self.file.line_of(decl_start.start);
        if decl_line.get() == 1 {
            return Vec::new();
        }
        // Line immediately above the declaration (attach site for doc runs).
        let attach_line = NonZeroU64::new(decl_line.get() - 1)
            .expect("a declaration after line 1 has a prior line");

        // Locate the consecutive run in the unconsumed suffix of `doc_index`.
        let cursor = self.doc_cursor;
        if cursor >= self.doc_index.len() {
            return Vec::new();
        }

        // Find the DocComment on `attach_line` (at most one per line in
        // practice; take the last if several somehow share a line).
        let end_rel = match self.doc_index[cursor..].binary_search_by_key(&attach_line, |e| e.line)
        {
            Ok(mut i) => {
                while cursor + i + 1 < self.doc_index.len()
                    && self.doc_index[cursor + i + 1].line == attach_line
                {
                    i += 1;
                }
                i
            }
            Err(_) => {
                // No attachable doc on the line immediately above the decl.
                // Advance past entries that can no longer attach to any later
                // declaration (decls are parsed in source order).
                self.advance_doc_cursor_before(decl_line);
                return Vec::new();
            }
        };

        // Walk backwards for consecutive line numbers.
        let mut start_rel = end_rel;
        let mut expect_line = attach_line;
        while start_rel > 0 {
            let prev_line = self.doc_index[cursor + start_rel - 1].line;
            if prev_line.get() + 1 == expect_line.get() {
                start_rel -= 1;
                expect_line = prev_line;
            } else {
                break;
            }
        }

        let abs_start = cursor + start_rel;
        let abs_end = cursor + end_rel; // inclusive

        let mut lines = Vec::with_capacity(abs_end - abs_start + 1);
        for entry in &self.doc_index[abs_start..=abs_end] {
            let raw = slice_source(self.file, entry.span);
            // DocLine.text = raw source slice minus the leading `///`, no trim.
            let text = raw
                .strip_prefix("///")
                .expect("DocComment trivia always begins with ///")
                .to_string();
            lines.push(DocLine {
                text,
                span: entry.span,
            });
        }

        // Tombstone attached DocComment entries (R-M2-15/23). Trivia is
        // span-ordered — binary search by start, O(log n) per entry. Indices
        // stay valid because compaction is deferred to end of parse.
        for entry in &self.doc_index[abs_start..=abs_end] {
            let start = entry.span.start;
            if let Ok(idx) = self.trivia.binary_search_by_key(&start, |t| t.span.start) {
                debug_assert_eq!(self.trivia[idx].kind, TriviaKind::DocComment);
                debug_assert_eq!(self.trivia[idx].span, entry.span);
                self.attached_trivia.push(idx);
            }
        }

        // Advance past the attached run (and any skipped entries before it).
        self.doc_cursor = abs_end + 1;
        lines
    }

    /// Drop trivia entries tombstoned by `take_doc_run`. Single O(n) pass;
    /// preserves order of remaining (unattached) entries.
    fn compact_attached_trivia(&mut self) {
        if self.attached_trivia.is_empty() {
            return;
        }
        let mut drop = vec![false; self.trivia.len()];
        for &i in &self.attached_trivia {
            drop[i] = true;
        }
        let mut i = 0;
        self.trivia.retain(|_| {
            let keep = !drop[i];
            i += 1;
            keep
        });
        self.attached_trivia.clear();
    }

    /// Advance `doc_cursor` past entries with `line < decl_line`. Those can
    /// no longer attach: declarations are parsed in source order.
    fn advance_doc_cursor_before(&mut self, decl_line: NonZeroU64) {
        while self.doc_cursor < self.doc_index.len()
            && self.doc_index[self.doc_cursor].line < decl_line
        {
            self.doc_cursor += 1;
        }
    }

    // ─────────────────────────── grammar ───────────────────────────

    /// Module-level recovery that guarantees cursor progress.
    ///
    /// `sync_decl`'s "enclosing closer" exception correctly leaves a closer
    /// unconsumed for block-level callers. At module level there is no
    /// enclosing construct, so a stray `}`/`)`/`]` would otherwise re-enter
    /// the module loop at the same position. If `sync_decl` did not advance,
    /// force one `bump` — except for a line-start decl keyword left behind by
    /// R-M2-36 (depth > entry), which the module loop must see next.
    fn sync_decl_module(&mut self, entry: u32) {
        let before = self.pos;
        self.sync_decl(entry);
        if self.pos == before {
            // R-M2-36: intentional leave-behind for the module loop.
            if is_decl_keyword(&self.peek().kind) {
                return;
            }
            self.bump();
        }
    }

    fn module(&mut self) -> Module {
        let mut imports = Vec::new();
        let mut decls = Vec::new();
        let mut seen_decl = false;

        loop {
            // Module level is Keep mode: Newlines separate items — skip them.
            while matches!(self.peek().kind, TokenKind::Newline) {
                self.bump();
            }
            if matches!(self.peek().kind, TokenKind::Eof) {
                break;
            }

            match &self.peek().kind {
                TokenKind::Import => {
                    if seen_decl {
                        let entry = self.delim_depth;
                        let span = self.peek().span;
                        let _ = self.error(
                            Code::E0012,
                            span,
                            "import must appear before any declaration".into(),
                            Some(
                                "move this import to the top of the file, before declarations"
                                    .into(),
                            ),
                        );
                        self.sync_decl_module(entry);
                        continue;
                    }
                    let entry = self.delim_depth;
                    match self.import() {
                        Ok(imp) => {
                            imports.push(imp);
                            // PLAN.md item 11: imports/decls are newline-separated.
                            if !matches!(self.peek().kind, TokenKind::Newline | TokenKind::Eof) {
                                let span = self.peek().span;
                                let _ = self.error(
                                    Code::E0011,
                                    span,
                                    "expected a newline between declarations".into(),
                                    None,
                                );
                                self.sync_decl_module(entry);
                            }
                        }
                        Err(Abort) => self.sync_decl_module(entry),
                    }
                }
                TokenKind::Function
                | TokenKind::Type
                | TokenKind::Let
                | TokenKind::Extern
                | TokenKind::Test
                | TokenKind::Async
                | TokenKind::Export => {
                    seen_decl = true;
                    let entry = self.delim_depth;
                    match self.decl() {
                        Ok(d) => {
                            decls.push(d);
                            // PLAN.md item 11: imports/decls are newline-separated.
                            if !matches!(self.peek().kind, TokenKind::Newline | TokenKind::Eof) {
                                let span = self.peek().span;
                                let _ = self.error(
                                    Code::E0011,
                                    span,
                                    "expected a newline between declarations".into(),
                                    None,
                                );
                                self.sync_decl_module(entry);
                            }
                        }
                        Err(Abort) => self.sync_decl_module(entry),
                    }
                }
                _ => {
                    // Non-declaration token at module level → E0013.
                    // (A bare `import` after decls is handled above; other
                    // garbage and bare expressions land here.)
                    // Do NOT set seen_decl: garbage is not a declaration, so a
                    // following import must not get a false E0012.
                    let entry = self.delim_depth;
                    let span = self.peek().span;
                    let found = describe_kind(&self.peek().kind);
                    let _ = self.error(
                        Code::E0013,
                        span,
                        format!("bare expression at module level (found {found})"),
                        Some(
                            "module level admits only imports and declarations \
                             (function, type, let, extern, test)"
                                .into(),
                        ),
                    );
                    self.sync_decl_module(entry);
                }
            }
        }

        Module { imports, decls }
    }

    fn import(&mut self) -> PResult<Import> {
        let start = self.peek().span;
        self.expect(&TokenKind::Import, "at the start of an import")?;

        // Named: `import { type A, B } from "path"`
        if matches!(self.peek().kind, TokenKind::LBrace) {
            let items = self.with_mode(NewlineMode::Skip, |p| p.named_import_items())?;
            // `from` is the contextual LowerIdent "from".
            match &self.peek().kind {
                TokenKind::LowerIdent(s) if s == "from" => {
                    self.bump();
                }
                other => {
                    let found = describe_kind(other);
                    let span = self.peek().span;
                    return Err(self.error(
                        Code::E0023,
                        span,
                        format!("expected `from` after named import list, found {found}"),
                        None,
                    ));
                }
            }
            let path = self.expect_string("as the import path")?;
            let span = Span {
                file: start.file,
                start: start.start,
                end: path.span.end,
            };
            return Ok(Import {
                span,
                path,
                kind: ImportKind::Named(items),
            });
        }

        // Plain / Alias: `import "path"` / `import "path" as name`
        let path = self.expect_string("as the import path")?;
        if self.eat(&TokenKind::As) {
            match &self.peek().kind {
                // `from` is contextual (§2.6): reserved inside import forms,
                // including the alias position.
                TokenKind::LowerIdent(s) if s == "from" => {
                    let span = self.peek().span;
                    Err(self.error(
                        Code::E0023,
                        span,
                        "`from` is reserved inside import forms and cannot be an import alias"
                            .into(),
                        Some("`from` is contextual (§2.6): choose another alias name".into()),
                    ))
                }
                TokenKind::LowerIdent(_) => {
                    let name = self.expect_lower("as the import alias")?;
                    let span = Span {
                        file: start.file,
                        start: start.start,
                        end: name.span.end,
                    };
                    Ok(Import {
                        span,
                        path,
                        kind: ImportKind::Alias(name),
                    })
                }
                TokenKind::UpperIdent(_) => {
                    let span = self.peek().span;
                    Err(self.error(
                        Code::E0023,
                        span,
                        "import alias must be a lowercase name".into(),
                        Some("the alias binds a module name and must be lowercase".into()),
                    ))
                }
                other => {
                    let found = describe_kind(other);
                    let span = self.peek().span;
                    Err(self.error(
                        Code::E0023,
                        span,
                        format!("expected a lowercase alias name after `as`, found {found}"),
                        Some("the alias binds a module name and must be lowercase".into()),
                    ))
                }
            }
        } else {
            let span = Span {
                file: start.file,
                start: start.start,
                end: path.span.end,
            };
            Ok(Import {
                span,
                path,
                kind: ImportKind::Plain,
            })
        }
    }

    /// Parse `{ type A, B, }` interior including braces. Caller sets Skip mode.
    fn named_import_items(&mut self) -> PResult<Vec<ImportItem>> {
        self.expect(&TokenKind::LBrace, "to open a named import list")?;
        let mut items = Vec::new();

        if !matches!(self.peek().kind, TokenKind::RBrace) {
            loop {
                if self.eat(&TokenKind::Type) {
                    // R-M2-24: lowercase after `type` is the same ruled error as a
                    // plain lowercase named import (functions cannot be imported).
                    if matches!(self.peek().kind, TokenKind::LowerIdent(_)) {
                        let span = self.peek().span;
                        return Err(self.error(
                            Code::E0023,
                            span,
                            "named import items must be types or constructors \
                             (uppercase names)"
                                .into(),
                            Some(
                                "functions are called qualified, e.g. `json.parse(...)`; \
                                 they cannot be imported by name"
                                    .into(),
                            ),
                        ));
                    }
                    let name = self.expect_upper("in a `type` import item")?;
                    items.push(ImportItem::Type(name));
                } else {
                    match &self.peek().kind {
                        TokenKind::UpperIdent(_) => {
                            let name = self.expect_upper("in a named import list")?;
                            items.push(ImportItem::Ctor(name));
                        }
                        TokenKind::LowerIdent(_) => {
                            let span = self.peek().span;
                            return Err(self.error(
                                Code::E0023,
                                span,
                                "named import items must be types or constructors \
                                 (uppercase names)"
                                    .into(),
                                Some(
                                    "functions are called qualified, e.g. `json.parse(...)`; \
                                     they cannot be imported by name"
                                        .into(),
                                ),
                            ));
                        }
                        other => {
                            let found = describe_kind(other);
                            let span = self.peek().span;
                            return Err(self.error(
                                Code::E0023,
                                span,
                                format!(
                                    "expected a type or constructor name in named import, \
                                     found {found}"
                                ),
                                None,
                            ));
                        }
                    }
                }

                if self.eat(&TokenKind::Comma) {
                    // Trailing comma allowed.
                    if matches!(self.peek().kind, TokenKind::RBrace) {
                        break;
                    }
                    continue;
                }
                break;
            }
        }

        self.expect(&TokenKind::RBrace, "to close a named import list")?;
        Ok(items)
    }
}

// ─────────────────────────── helpers ───────────────────────────

fn span_join(a: Span, b: Span) -> Span {
    Span {
        file: a.file,
        start: a.start,
        end: b.end,
    }
}

fn is_closer_kind(kind: &TokenKind) -> bool {
    matches!(
        kind,
        TokenKind::RParen
            | TokenKind::RBracket
            | TokenKind::RBrace
            | TokenKind::TemplateTail(_)
            | TokenKind::JsxEmbedTail(_)
    )
}

fn is_decl_keyword(kind: &TokenKind) -> bool {
    matches!(
        kind,
        TokenKind::Import
            | TokenKind::Export
            | TokenKind::Function
            | TokenKind::Type
            | TokenKind::Let
            | TokenKind::Extern
            | TokenKind::Test
            | TokenKind::Async
    )
}

/// Equality for payload-free kinds only (eat/expect contract).
fn kind_eq_payload_free(a: &TokenKind, b: &TokenKind) -> bool {
    // Payload-free variants compare equal to themselves under PartialEq when
    // constructed without data; for the few that carry data this still works
    // only when both sides share the same discriminant AND equal payload —
    // callers must pass payload-free kinds only.
    std::mem::discriminant(a) == std::mem::discriminant(b)
        && matches!(
            b,
            TokenKind::Let
                | TokenKind::Function
                | TokenKind::Type
                | TokenKind::Export
                | TokenKind::Import
                | TokenKind::As
                | TokenKind::If
                | TokenKind::Else
                | TokenKind::Match
                | TokenKind::Return
                | TokenKind::Produce
                | TokenKind::Async
                | TokenKind::Await
                | TokenKind::Try
                | TokenKind::Extern
                | TokenKind::Test
                | TokenKind::Panic
                | TokenKind::Inspect
                | TokenKind::True
                | TokenKind::False
                | TokenKind::Void
                | TokenKind::Private
                | TokenKind::LParen
                | TokenKind::RParen
                | TokenKind::LBracket
                | TokenKind::RBracket
                | TokenKind::LBrace
                | TokenKind::RBrace
                | TokenKind::Comma
                | TokenKind::Colon
                | TokenKind::Dot
                | TokenKind::DotDot
                | TokenKind::Ellipsis
                | TokenKind::Question
                | TokenKind::QuestionDot
                | TokenKind::QuestionQuestion
                | TokenKind::Pipe
                | TokenKind::PipeGt
                | TokenKind::PipeQGt
                | TokenKind::PipePipe
                | TokenKind::Plus
                | TokenKind::Minus
                | TokenKind::Star
                | TokenKind::Slash
                | TokenKind::Percent
                | TokenKind::Lt
                | TokenKind::Le
                | TokenKind::Gt
                | TokenKind::Ge
                | TokenKind::EqEq
                | TokenKind::NotEq
                | TokenKind::AmpAmp
                | TokenKind::Bang
                | TokenKind::Eq
                | TokenKind::FatArrow
                | TokenKind::Underscore
                | TokenKind::Newline
                | TokenKind::Eof
        )
}

/// Sanitize a cooked payload for interpolation into a diagnostic message:
/// control/invisible characters are named U+XXXX (never embedded raw) and
/// the result is truncated to a 40-char prefix + `…` (renderer ruling,
/// DECISIONS.md; shared with the lexer via char_display/truncate_lexeme).
fn sanitize_payload(s: &str) -> String {
    let mapped: String = s
        .chars()
        .map(|c| {
            if is_invisible(c) {
                char_display(c)
            } else {
                c.to_string()
            }
        })
        .collect();
    truncate_lexeme(&mapped)
}

fn describe_kind(kind: &TokenKind) -> String {
    match kind {
        TokenKind::LowerIdent(s) => format!("`{}`", sanitize_payload(s)),
        TokenKind::UpperIdent(s) => format!("`{}`", sanitize_payload(s)),
        TokenKind::Int(n) => format!("integer `{n}`"),
        TokenKind::Float(n) => format!("float `{n}`"),
        TokenKind::Str(s) => format!("string \"{}\"", sanitize_payload(s)),
        TokenKind::TemplateHead(_) => "template head".into(),
        TokenKind::TemplateMiddle(_) => "template middle".into(),
        TokenKind::TemplateTail(_) => "template tail".into(),
        TokenKind::TemplateComplete(_) => "template".into(),
        TokenKind::JsxEmbedHead(_) => "JSX embed head".into(),
        TokenKind::JsxEmbedMiddle(_) => "JSX embed middle".into(),
        TokenKind::JsxEmbedTail(_) => "JSX embed tail".into(),
        TokenKind::JsxEmbedComplete(_) => "JSX embed body".into(),
        TokenKind::Let => "`let`".into(),
        TokenKind::Function => "`function`".into(),
        TokenKind::Type => "`type`".into(),
        TokenKind::Export => "`export`".into(),
        TokenKind::Import => "`import`".into(),
        TokenKind::As => "`as`".into(),
        TokenKind::If => "`if`".into(),
        TokenKind::Else => "`else`".into(),
        TokenKind::Match => "`match`".into(),
        TokenKind::Return => "`return`".into(),
        TokenKind::Produce => "`produce`".into(),
        TokenKind::Async => "`async`".into(),
        TokenKind::Await => "`await`".into(),
        TokenKind::Try => "`try`".into(),
        TokenKind::Extern => "`extern`".into(),
        TokenKind::Test => "`test`".into(),
        TokenKind::Panic => "`panic`".into(),
        TokenKind::Inspect => "`inspect`".into(),
        TokenKind::True => "`true`".into(),
        TokenKind::False => "`false`".into(),
        TokenKind::Void => "`void`".into(),
        TokenKind::Private => "`private`".into(),
        TokenKind::LParen => "`(`".into(),
        TokenKind::RParen => "`)`".into(),
        TokenKind::LBracket => "`[`".into(),
        TokenKind::RBracket => "`]`".into(),
        TokenKind::LBrace => "`{`".into(),
        TokenKind::RBrace => "`}`".into(),
        TokenKind::Comma => "`,`".into(),
        TokenKind::Colon => "`:`".into(),
        TokenKind::Dot => "`.`".into(),
        TokenKind::DotDot => "`..`".into(),
        TokenKind::Ellipsis => "`...`".into(),
        TokenKind::Question => "`?`".into(),
        TokenKind::QuestionDot => "`?.`".into(),
        TokenKind::QuestionQuestion => "`??`".into(),
        TokenKind::Pipe => "`|`".into(),
        TokenKind::PipeGt => "`|>`".into(),
        TokenKind::PipeQGt => "`|?>`".into(),
        TokenKind::PipePipe => "`||`".into(),
        TokenKind::Plus => "`+`".into(),
        TokenKind::Minus => "`-`".into(),
        TokenKind::Star => "`*`".into(),
        TokenKind::Slash => "`/`".into(),
        TokenKind::Percent => "`%`".into(),
        TokenKind::Lt => "`<`".into(),
        TokenKind::Le => "`<=`".into(),
        TokenKind::Gt => "`>`".into(),
        TokenKind::Ge => "`>=`".into(),
        TokenKind::EqEq => "`==`".into(),
        TokenKind::NotEq => "`!=`".into(),
        TokenKind::AmpAmp => "`&&`".into(),
        TokenKind::Bang => "`!`".into(),
        TokenKind::Eq => "`=`".into(),
        TokenKind::FatArrow => "`=>`".into(),
        TokenKind::Underscore => "`_`".into(),
        TokenKind::Newline => "newline".into(),
        TokenKind::Eof => "end of file".into(),
    }
}

fn slice_source(file: &SourceFile, span: Span) -> &str {
    let text = file.text();
    let start = (span.start as usize).min(text.len());
    let end = (span.end as usize).min(text.len());
    let start = if start > text.len() {
        text.len()
    } else {
        // Spans from the lexer sit on char boundaries; clamp defensively.
        let mut s = start;
        while s < text.len() && !text.is_char_boundary(s) {
            s += 1;
        }
        s
    };
    let end = {
        let mut e = end.max(start);
        while e > start && e < text.len() && !text.is_char_boundary(e) {
            e -= 1;
        }
        // if e landed past len somehow
        e.min(text.len()).max(start)
    };
    &text[start..end]
}

#[cfg(test)]
pub(crate) mod test_util;

#[cfg(test)]
mod tests {
    #[test]
    fn source_origin_mismatch_space_vs_tab() {
        use crate::diag::{FileId, SourceFile, SourceFileInput};
        use crate::lexer::lex;
        use crate::parser::{ParseInputErrorKind, parse};

        let clean = SourceFile::new(SourceFileInput {
            id: FileId(0),
            name: "t.ono".into(),
            text: "let x = 1\n".into(),
        })
        .unwrap();
        let lexed = lex(&clean);
        let foreign = SourceFile::new(SourceFileInput {
            id: FileId(0),
            name: "t.ono".into(),
            text: "let\tx = 1\n".into(),
        })
        .unwrap();
        let err = match parse(&foreign, lexed) {
            Err(e) => e,
            Ok(_) => panic!("must refuse origin mismatch"),
        };
        assert_eq!(err.kind(), ParseInputErrorKind::SourceOriginMismatch);
    }

    #[test]
    fn lex_dirty_refuses_parse() {
        use crate::diag::{FileId, SourceFile, SourceFileInput};
        use crate::lexer::lex;
        use crate::parser::{ParseInputErrorKind, parse};

        let file = SourceFile::new(SourceFileInput {
            id: FileId(0),
            name: "t.ono".into(),
            text: "let x = ;\n".into(),
        })
        .unwrap();
        let lexed = lex(&file);
        assert!(!lexed.diagnostics().is_empty());
        let err = match parse(&file, lexed) {
            Err(e) => e,
            Ok(_) => panic!("must refuse dirty lex"),
        };
        assert_eq!(err.kind(), ParseInputErrorKind::LexDiagnosticsPresent);
        assert!(!err.lexed().diagnostics().is_empty());
    }

    #[test]
    fn matched_lex_parse_ok() {
        use crate::diag::{FileId, SourceFile, SourceFileInput};
        use crate::lexer::lex;
        use crate::parser::parse;

        let file = SourceFile::new(SourceFileInput {
            id: FileId(0),
            name: "t.ono".into(),
            text: "let x = 1\n".into(),
        })
        .unwrap();
        let lexed = lex(&file);
        let parsed = parse(&file, lexed).expect("matched origin");
        assert!(parsed.diagnostics().is_empty());
        assert_eq!(parsed.module().decls.len(), 1);
    }

    use crate::ast::{Decl, ImportItem, ImportKind};
    use crate::diag::Code;
    use crate::parser::test_util::*;

    #[test]
    fn three_import_forms() {
        let out = parse_src(
            r#"import "ono:list"
import "ono:option" as opt
import { type A, B } from "file:./geo/shapes.ono"
"#,
        );
        assert!(
            out.diagnostics().is_empty(),
            "unexpected diagnostics: {:?}",
            out.diagnostics()
        );
        assert_eq!(out.module().imports.len(), 3);

        assert_eq!(out.module().imports[0].path.value, "ono:list");
        assert_eq!(out.module().imports[0].kind, ImportKind::Plain);

        assert_eq!(out.module().imports[1].path.value, "ono:option");
        match &out.module().imports[1].kind {
            ImportKind::Alias(name) => assert_eq!(name.name, "opt"),
            other => panic!("expected Alias, got {other:?}"),
        }

        assert_eq!(out.module().imports[2].path.value, "file:./geo/shapes.ono");
        match &out.module().imports[2].kind {
            ImportKind::Named(items) => {
                assert_eq!(items.len(), 2);
                match &items[0] {
                    ImportItem::Type(n) => assert_eq!(n.name, "A"),
                    other => panic!("expected Type(A), got {other:?}"),
                }
                match &items[1] {
                    ImportItem::Ctor(n) => assert_eq!(n.name, "B"),
                    other => panic!("expected Ctor(B), got {other:?}"),
                }
            }
            other => panic!("expected Named, got {other:?}"),
        }
    }

    #[test]
    fn named_import_lowercase_is_e0023_with_qualified_hint() {
        let out = parse_src(r#"import { parse } from "ono:json""#);
        assert!(
            out.diagnostics().iter().any(|d| d.code == Code::E0023),
            "expected E0023, got {:?}",
            out.diagnostics()
        );
        let d = out
            .diagnostics
            .iter()
            .find(|d| d.code == Code::E0023)
            .unwrap();
        let hint = d.hint.as_deref().unwrap_or("");
        assert!(
            hint.contains("json.parse") || hint.contains("called qualified"),
            "hint should mention qualified calls, got: {hint:?}; message: {}",
            d.message
        );
    }

    #[test]
    fn import_alias_uppercase_is_e0023() {
        let out = parse_src(r#"import "ono:option" as Opt"#);
        assert!(
            out.diagnostics().iter().any(|d| d.code == Code::E0023),
            "expected E0023, got {:?}",
            out.diagnostics()
        );
        let d = out
            .diagnostics
            .iter()
            .find(|d| d.code == Code::E0023)
            .unwrap();
        let blob = format!("{} {}", d.message, d.hint.as_deref().unwrap_or(""));
        assert!(
            blob.to_lowercase().contains("lowercase") || blob.contains("module name"),
            "message/hint should require lowercase alias, got: {blob}"
        );
    }

    #[test]
    fn import_alias_from_is_e0023() {
        // §2.6: `from` is reserved inside import forms, including aliases.
        let out = parse_src("import \"m\" as from\nlet y = 1\n");
        let e0023: Vec<_> = out
            .diagnostics
            .iter()
            .filter(|d| d.code == Code::E0023)
            .collect();
        assert_eq!(
            e0023.len(),
            1,
            "expected exactly one E0023, got {:?}",
            out.diagnostics()
        );
        assert!(
            e0023[0].message.contains("`from` is reserved"),
            "message should reserve `from`, got: {}",
            e0023[0].message
        );
    }

    #[test]
    fn from_as_ordinary_identifier_is_clean() {
        // §2.6: outside import forms, `from` is an ordinary identifier.
        let out = parse_src("let from = 1\n");
        assert!(
            out.diagnostics().is_empty(),
            "expected zero diagnostics for `let from = 1`, got {:?}",
            out.diagnostics()
        );
    }

    #[test]
    fn import_after_decl_is_e0012() {
        // `let` is a real declaration now; import-after-decl is E0012 only.
        let out = parse_src("let x = 1\nimport \"a\"\n");
        assert!(
            out.diagnostics().iter().any(|d| d.code == Code::E0012),
            "expected E0012 for import-after-decl, got {:?}",
            out.diagnostics()
        );
        assert!(
            out.module().decls.iter().any(|d| matches!(d, Decl::Let(_))),
            "let decl must land in the AST, got {:?}",
            out.module().decls
        );
    }

    #[test]
    fn recovery_progress_two_malformed_decls() {
        // Normative regression (PLAN.md item 14): two adjacent malformed
        // DECLARATIONS yield exactly two diagnostics and terminate.
        // `type = |` fails at the type name (expected UpperIdent, found `=`).
        let out = parse_src("type = |\ntype = |\n");
        assert_eq!(
            out.diagnostics().len(),
            2,
            "expected exactly two diagnostics, got {:?}",
            out.diagnostics()
        );
        assert!(
            out.diagnostics().iter().all(|d| d.code == Code::E0011),
            "expected two E0011 diagnostics, got {:?}",
            out.diagnostics()
        );
    }

    #[test]
    fn stray_module_closer_terminates() {
        // Stray `}` at module level must produce exactly one E0013 and
        // terminate — not hang re-emitting diagnostics forever.
        let out = parse_src("}");
        assert_eq!(
            out.diagnostics().len(),
            1,
            "expected exactly one diagnostic, got {:?}",
            out.diagnostics()
        );
        assert_eq!(
            out.diagnostics()[0].code,
            Code::E0013,
            "expected E0013, got {:?}",
            out.diagnostics()
        );
    }

    #[test]
    fn stray_module_closer_then_decl() {
        // `}` then a real let: one E0013 for the closer; recovery must
        // consume it and continue so the let parses cleanly.
        let out = parse_src("}\nlet y = 1\n");
        assert_eq!(
            out.diagnostics().len(),
            1,
            "expected exactly one diagnostic, got {:?}",
            out.diagnostics()
        );
        assert_eq!(
            out.diagnostics()[0].code,
            Code::E0013,
            "diagnostic should be E0013 for stray closer, got {:?}",
            out.diagnostics()
        );
        assert_eq!(out.module().decls.len(), 1);
        match &out.module().decls[0] {
            Decl::Let(l) => {
                assert_eq!(l.name.name, "y");
                assert_int(&l.value, 1);
            }
            other => panic!("expected Let, got {other:?}"),
        }
    }

    #[test]
    fn doc_attaches_to_type_decl() {
        let out = parse_src("/// doc line\ntype X = Int\n");
        assert!(
            out.diagnostics().is_empty(),
            "unexpected diagnostics: {:?}",
            out.diagnostics()
        );
        match &out.module().decls[0] {
            Decl::TypeAbstract(t) => {
                assert_eq!(t.doc.len(), 1);
                assert_eq!(t.doc[0].text, " doc line");
            }
            other => panic!("expected TypeAbstract, got {other:?}"),
        }
        // Attached doc removed from trivia.
        assert!(
            !out.trivia()
                .iter()
                .any(|t| t.kind == crate::lexer::TriviaKind::DocComment),
            "attached DocComment should be removed from trivia"
        );
    }

    #[test]
    fn doc_blank_line_detaches() {
        let out = parse_src("/// doc line\n\ntype X = Int\n");
        assert!(
            out.diagnostics().is_empty(),
            "unexpected diagnostics: {:?}",
            out.diagnostics()
        );
        match &out.module().decls[0] {
            Decl::TypeAbstract(t) => {
                assert!(
                    t.doc.is_empty(),
                    "blank line must break doc attachment, got {:?}",
                    t.doc
                );
            }
            other => panic!("expected TypeAbstract, got {other:?}"),
        }
        // Unattached doc stays in trivia.
        assert!(
            out.trivia()
                .iter()
                .any(|t| t.kind == crate::lexer::TriviaKind::DocComment),
            "unattached DocComment must remain in trivia"
        );
    }

    #[test]
    fn describe_kind_sanitizes_string_payloads() {
        use super::describe_kind;
        use crate::token::TokenKind;

        let msg = describe_kind(&TokenKind::Str("\u{1B}hello".into()));
        assert!(
            msg.contains("U+001B"),
            "control char must be named U+001B, got {msg:?}"
        );
        assert!(
            !msg.contains('\u{1B}'),
            "raw ESC must not appear in message, got {msg:?}"
        );

        let long: String = "a".repeat(200);
        let msg = describe_kind(&TokenKind::Str(long));
        // format!("string \"{}\"", …) — extract the interpolated payload.
        let start = msg.find('"').expect("opening quote");
        let end = msg.rfind('"').expect("closing quote");
        let payload = &msg[start + 1..end];
        assert!(
            payload.ends_with('…'),
            "long payload must be truncated with …, got {msg:?}"
        );
        let visible = payload.chars().count();
        assert!(
            visible <= 41,
            "interpolated part must be ≤ 40 chars + …, got {visible} in {msg:?}"
        );
    }
}
