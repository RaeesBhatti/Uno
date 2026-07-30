//! Token kinds for the Ono lexer (spec §2.2–§2.6).

use crate::diag::Span;

#[derive(Debug, Clone, PartialEq)]
pub enum TokenKind {
    // ── identifiers (§2.2 — casing is syntax, so the split is lexical) ──
    LowerIdent(String),
    UpperIdent(String),

    // ── keywords (§2.6). `from` is contextual and lexes as LowerIdent;
    //    the parser recognizes it inside import forms only (DECISIONS.md). ──
    Let,
    Function,
    Type,
    Export,
    Import,
    As,
    If,
    Else,
    Match,
    Return,
    /// Expression-block / match-arm result (`produce e`). Not function exit.
    Produce,
    Async,
    Await,
    /// Prefix Result-propagation (`try e`). Replaces postfix `?` (R-TRY).
    Try,
    Extern,
    Test,
    Panic,
    Inspect,
    True,
    False,
    /// Unit type and sole unit value (`void`). R-VOID.
    Void,
    /// Shape-field privacy (`private items: List<T>`). R-PRIVATE-FIELD.
    Private,

    // ── literals (§2.3) ──
    /// Range-checked at lex time to ±(2^53 − 1) (§3.1), so the value fits.
    Int(i64),
    Float(f64),
    /// Cooked value — escapes already processed.
    Str(String),

    // ── templates (§2.3): four kinds, each carrying its cooked text part ──
    /// `` `text${ ``
    TemplateHead(String),
    /// `}text${`
    TemplateMiddle(String),
    /// `` }text` ``
    TemplateTail(String),
    /// `` `text` `` — a hole-free template (its desugaring has an empty holes
    /// list; §2.3 never requires a hole).
    TemplateComplete(String),

    // ── JSX embeds (R-JSX-EMBED): free text inside <script>/<style> ──
    // Mirror template parts: opaque body text + `${onoExpr}` splices.
    // Host punctuation (`;`, `'`, `$`, …) is not Ono-lexed; only splice holes are.
    /// Text before the first `${` in a script/style body.
    JsxEmbedHead(String),
    /// Text between `}` of one splice and the next `${`.
    JsxEmbedMiddle(String),
    /// Text after the last splice, before `</script>` / `</style>`.
    JsxEmbedTail(String),
    /// Hole-free script/style body (may be empty).
    JsxEmbedComplete(String),

    // ── punctuation & operators (§2.3–§4.3) ──
    LParen,
    RParen,
    LBracket,
    RBracket,
    LBrace,
    RBrace,
    Comma,
    Colon,
    /// `.` — field access / qualified call (§6).
    Dot,
    /// `..` — constructor spread `User(..u, active: false)` (§3.3).
    DotDot,
    /// `...` — record/list spread and rest patterns (§3.2, §4.5).
    Ellipsis,
    /// `?` — ternary middle (`cond ? then : else`). Not Result-propagation (R-TRY).
    Question,
    /// `?.` — lifted field access; a single token (§4.3, §6.3).
    QuestionDot,
    /// `??` — option coalescing (§6.3).
    QuestionQuestion,
    /// `|` — type-declaration continuation (§2.4, §3.3).
    Pipe,
    /// `|>` (§4.4).
    PipeGt,
    /// `|?>` (§4.4).
    PipeQGt,
    /// `||` (§4.3).
    PipePipe,
    Plus,
    Minus,
    Star,
    Slash,
    Percent,
    Lt,
    Le,
    Gt,
    Ge,
    EqEq,
    NotEq,
    AmpAmp,
    Bang,
    Eq,
    /// `=>` (§4.5, §4.6).
    FatArrow,
    /// `_` — the standalone pattern wildcard (§4.5).
    Underscore,

    /// §2.4 — newlines terminate constructs; runs of Newline tokens are
    /// deleted before a continuation token by the lexer's single suppression
    /// pass. The full lexer ↔ parser newline contract lives in DECISIONS.md.
    Newline,
    Eof,
}

impl TokenKind {
    /// §2.4's continuation tokens — exactly the 20-entry list
    /// `|> |?> . ?. ?? | + - * / % == != < <= > >= && || =>`.
    /// Note `..` and `...` are NOT in the list.
    pub fn is_continuation(&self) -> bool {
        matches!(
            self,
            TokenKind::PipeGt
                | TokenKind::PipeQGt
                | TokenKind::Dot
                | TokenKind::QuestionDot
                | TokenKind::QuestionQuestion
                | TokenKind::Pipe
                | TokenKind::Plus
                | TokenKind::Minus
                | TokenKind::Star
                | TokenKind::Slash
                | TokenKind::Percent
                | TokenKind::EqEq
                | TokenKind::NotEq
                | TokenKind::Lt
                | TokenKind::Le
                | TokenKind::Gt
                | TokenKind::Ge
                | TokenKind::AmpAmp
                | TokenKind::PipePipe
                | TokenKind::FatArrow
        )
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct Token {
    pub kind: TokenKind,
    pub span: Span,
}

/// The unconditional keywords of §2.6. `from` is deliberately absent
/// (contextual — lexed as an ordinary identifier). Crate-internal: the lexer
/// is the only consumer — the parser consumes `Token` values, never this
/// table (law 7: minimal public surface).
pub(crate) fn keyword(ident: &str) -> Option<TokenKind> {
    Some(match ident {
        "let" => TokenKind::Let,
        "function" => TokenKind::Function,
        "type" => TokenKind::Type,
        "export" => TokenKind::Export,
        "import" => TokenKind::Import,
        "as" => TokenKind::As,
        "if" => TokenKind::If,
        "else" => TokenKind::Else,
        "match" => TokenKind::Match,
        "return" => TokenKind::Return,
        "produce" => TokenKind::Produce,
        "async" => TokenKind::Async,
        "await" => TokenKind::Await,
        "try" => TokenKind::Try,
        "extern" => TokenKind::Extern,
        "test" => TokenKind::Test,
        "panic" => TokenKind::Panic,
        "inspect" => TokenKind::Inspect,
        "true" => TokenKind::True,
        "false" => TokenKind::False,
        "void" => TokenKind::Void,
        "private" => TokenKind::Private,
        _ => return None,
    })
}
