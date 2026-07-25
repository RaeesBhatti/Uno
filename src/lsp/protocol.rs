//! JSON-RPC 2.0 framing + LSP message types used by `ono lsp`.
//!
//! Wire format: `Content-Length: <n>\r\n\r\n<body>` (LSP header). Positions
//! use UTF-16 code units per LSP 3.17 default `positionEncoding`.

use std::io::{self, BufRead, Write};

use serde::{Deserialize, Serialize};
use serde_json::Value;

// ─────────────────────────── framing ───────────────────────────

/// Read one LSP message body from a buffered reader.
///
/// Returns `None` on clean EOF before any header bytes. Incomplete headers
/// or bodies surface as `io::Error` (never silent partial reads).
pub fn read_message(reader: &mut impl BufRead) -> io::Result<Option<Vec<u8>>> {
    let mut content_length: Option<usize> = None;
    let mut saw_header_line = false;
    loop {
        let mut line = String::new();
        let n = reader.read_line(&mut line)?;
        if n == 0 {
            if !saw_header_line {
                return Ok(None);
            }
            return Err(io::Error::new(
                io::ErrorKind::UnexpectedEof,
                "EOF mid-header",
            ));
        }
        saw_header_line = true;
        // Header lines end with \r\n (or bare \n for tolerant readers).
        let trimmed = line.trim_end_matches(['\r', '\n']);
        if trimmed.is_empty() {
            break;
        }
        let lower = trimmed.to_ascii_lowercase();
        if let Some(rest) = lower.strip_prefix("content-length:") {
            let raw = rest.trim();
            let len: usize = raw.parse().map_err(|e| {
                io::Error::new(
                    io::ErrorKind::InvalidData,
                    format!("invalid Content-Length `{raw}`: {e}"),
                )
            })?;
            content_length = Some(len);
        }
        // Content-Type and unknown headers are ignored (LSP allows them).
    }
    let Some(len) = content_length else {
        return Err(io::Error::new(
            io::ErrorKind::InvalidData,
            "LSP message missing Content-Length header",
        ));
    };
    let mut body = vec![0u8; len];
    reader.read_exact(&mut body)?;
    Ok(Some(body))
}

/// Write one LSP message body with a Content-Length header.
pub fn write_message(writer: &mut impl Write, body: &[u8]) -> io::Result<()> {
    write!(writer, "Content-Length: {}\r\n\r\n", body.len())?;
    writer.write_all(body)?;
    writer.flush()?;
    Ok(())
}

// ─────────────────────────── JSON-RPC envelope ───────────────────────────

#[derive(Debug, Deserialize)]
pub struct IncomingMessage {
    #[serde(default)]
    #[allow(dead_code)] // validated by clients; we don't branch on it
    pub jsonrpc: Option<String>,
    pub id: Option<RequestId>,
    pub method: Option<String>,
    #[serde(default)]
    pub params: Value,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(untagged)]
pub enum RequestId {
    Number(i64),
    String(String),
}

#[derive(Debug, Serialize)]
pub struct ResponseMessage {
    pub jsonrpc: &'static str,
    pub id: RequestId,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub result: Option<Value>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub error: Option<ResponseError>,
}

#[derive(Debug, Serialize)]
pub struct ResponseError {
    pub code: i32,
    pub message: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub data: Option<Value>,
}

#[derive(Debug, Serialize)]
pub struct NotificationMessage {
    pub jsonrpc: &'static str,
    pub method: &'static str,
    pub params: Value,
}

pub const PARSE_ERROR: i32 = -32700;
pub const INVALID_REQUEST: i32 = -32600;
pub const METHOD_NOT_FOUND: i32 = -32601;
pub const INVALID_PARAMS: i32 = -32602;
pub const SERVER_NOT_INITIALIZED: i32 = -32002;
pub const REQUEST_FAILED: i32 = -32803;

impl ResponseMessage {
    pub fn success(id: RequestId, result: Value) -> Self {
        ResponseMessage {
            jsonrpc: "2.0",
            id,
            result: Some(result),
            error: None,
        }
    }

    pub fn failure(id: RequestId, code: i32, message: impl Into<String>) -> Self {
        ResponseMessage {
            jsonrpc: "2.0",
            id,
            result: None,
            error: Some(ResponseError {
                code,
                message: message.into(),
                data: None,
            }),
        }
    }
}

impl NotificationMessage {
    pub fn new(method: &'static str, params: Value) -> Self {
        NotificationMessage {
            jsonrpc: "2.0",
            method,
            params,
        }
    }
}

// ─────────────────────────── LSP geometry ───────────────────────────

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct Position {
    /// Zero-based line index.
    pub line: u32,
    /// Zero-based UTF-16 code-unit offset within the line.
    pub character: u32,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct Range {
    pub start: Position,
    pub end: Position,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Location {
    pub uri: String,
    pub range: Range,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TextEdit {
    pub range: Range,
    pub new_text: String,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WorkspaceEdit {
    /// URI → text edits. Prefer this simple form over versioned documentChanges.
    pub changes: std::collections::BTreeMap<String, Vec<TextEdit>>,
}

// ─────────────────────────── diagnostics ───────────────────────────

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(u8)]
#[allow(dead_code)] // full LSP enum; only Error is emitted today
pub enum DiagnosticSeverity {
    Error = 1,
    Warning = 2,
    Information = 3,
    Hint = 4,
}

impl Serialize for DiagnosticSeverity {
    fn serialize<S: serde::Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        serializer.serialize_u8(*self as u8)
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Diagnostic {
    pub range: Range,
    pub severity: DiagnosticSeverity,
    pub code: String,
    #[serde(default = "default_diag_source")]
    pub source: String,
    pub message: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub data: Option<Value>,
}

fn default_diag_source() -> String {
    "ono".into()
}

impl DiagnosticSeverity {
    fn from_u8(v: u8) -> Option<Self> {
        match v {
            1 => Some(DiagnosticSeverity::Error),
            2 => Some(DiagnosticSeverity::Warning),
            3 => Some(DiagnosticSeverity::Information),
            4 => Some(DiagnosticSeverity::Hint),
            _ => None,
        }
    }
}

impl<'de> Deserialize<'de> for DiagnosticSeverity {
    fn deserialize<D: serde::Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        let v = u8::deserialize(deserializer)?;
        DiagnosticSeverity::from_u8(v)
            .ok_or_else(|| serde::de::Error::custom(format!("invalid DiagnosticSeverity {v}")))
    }
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct PublishDiagnosticsParams {
    pub uri: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub version: Option<i32>,
    pub diagnostics: Vec<Diagnostic>,
}

// ─────────────────────────── text document sync ───────────────────────────

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TextDocumentItem {
    pub uri: String,
    #[serde(default)]
    #[allow(dead_code)] // client metadata; not used for analysis
    pub language_id: String,
    pub version: i32,
    pub text: String,
}

#[derive(Debug, Deserialize)]
pub struct TextDocumentIdentifier {
    pub uri: String,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct VersionedTextDocumentIdentifier {
    pub uri: String,
    pub version: i32,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DidOpenTextDocumentParams {
    pub text_document: TextDocumentItem,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DidChangeTextDocumentParams {
    pub text_document: VersionedTextDocumentIdentifier,
    pub content_changes: Vec<TextDocumentContentChangeEvent>,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TextDocumentContentChangeEvent {
    /// Full-document sync: range is omitted. Range edits are accepted by
    /// applying only when the full text is provided (`text` always required).
    #[serde(default)]
    pub range: Option<Range>,
    pub text: String,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DidCloseTextDocumentParams {
    pub text_document: TextDocumentIdentifier,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TextDocumentPositionParams {
    pub text_document: TextDocumentIdentifier,
    pub position: Position,
}

// ─────────────────────────── hover / completion / symbols ───────────────────────────

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct MarkupContent {
    pub kind: &'static str,
    pub value: String,
}

/// LSP DocumentHighlightKind.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(u8)]
pub enum DocumentHighlightKind {
    Text = 1,
    Read = 2,
    Write = 3,
}

impl Serialize for DocumentHighlightKind {
    fn serialize<S: serde::Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        serializer.serialize_u8(*self as u8)
    }
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct DocumentHighlight {
    pub range: Range,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub kind: Option<DocumentHighlightKind>,
}

#[derive(Debug, Serialize)]
pub struct Hover {
    pub contents: MarkupContent,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub range: Option<Range>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(u8)]
#[allow(dead_code)] // full LSP CompletionItemKind set
pub enum CompletionItemKind {
    Text = 1,
    Method = 2,
    Function = 3,
    Constructor = 4,
    Field = 5,
    Variable = 6,
    Class = 7,
    Interface = 8,
    Module = 9,
    Property = 10,
    Unit = 11,
    Value = 12,
    Enum = 13,
    Keyword = 14,
    Snippet = 15,
    Color = 16,
    File = 17,
    Reference = 18,
    Folder = 19,
    EnumMember = 20,
    Constant = 21,
    Struct = 22,
    Event = 23,
    Operator = 24,
    TypeParameter = 25,
}

impl Serialize for CompletionItemKind {
    fn serialize<S: serde::Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        serializer.serialize_u8(*self as u8)
    }
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CompletionItem {
    pub label: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub kind: Option<CompletionItemKind>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub detail: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub insert_text: Option<String>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(u8)]
#[allow(dead_code)] // full LSP SymbolKind set
pub enum SymbolKind {
    File = 1,
    Module = 2,
    Namespace = 3,
    Package = 4,
    Class = 5,
    Method = 6,
    Property = 7,
    Field = 8,
    Constructor = 9,
    Enum = 10,
    Interface = 11,
    Function = 12,
    Variable = 13,
    Constant = 14,
    String = 15,
    Number = 16,
    Boolean = 17,
    Array = 18,
    Object = 19,
    Key = 20,
    Null = 21,
    EnumMember = 22,
    Struct = 23,
    Event = 24,
    Operator = 25,
    TypeParameter = 26,
}

impl Serialize for SymbolKind {
    fn serialize<S: serde::Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        serializer.serialize_u8(*self as u8)
    }
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct DocumentSymbol {
    pub name: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub detail: Option<String>,
    pub kind: SymbolKind,
    pub range: Range,
    pub selection_range: Range,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub children: Vec<DocumentSymbol>,
}

// ─────────────────────────── signature help ───────────────────────────

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SignatureHelp {
    pub signatures: Vec<SignatureInformation>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub active_signature: Option<u32>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub active_parameter: Option<u32>,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SignatureInformation {
    pub label: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub documentation: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub parameters: Option<Vec<ParameterInformation>>,
}

#[derive(Debug, Serialize)]
pub struct ParameterInformation {
    pub label: String,
}

// ─────────────────────────── code action / rename / refs ───────────────────────────

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ReferenceParams {
    pub text_document: TextDocumentIdentifier,
    pub position: Position,
    pub context: ReferenceContext,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ReferenceContext {
    pub include_declaration: bool,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RenameParams {
    pub text_document: TextDocumentIdentifier,
    pub position: Position,
    pub new_name: String,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CodeActionParams {
    pub text_document: TextDocumentIdentifier,
    pub range: Range,
    pub context: CodeActionContext,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CodeActionContext {
    #[serde(default)]
    pub diagnostics: Vec<Diagnostic>,
    #[serde(default)]
    #[allow(dead_code)]
    pub only: Option<Vec<String>>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CodeAction {
    pub title: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub kind: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub diagnostics: Option<Vec<Diagnostic>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub edit: Option<WorkspaceEdit>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub is_preferred: Option<bool>,
}

// ─────────────────────────── semantic tokens ───────────────────────────

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SemanticTokensLegend {
    pub token_types: &'static [&'static str],
    pub token_modifiers: &'static [&'static str],
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SemanticTokensOptions {
    pub legend: SemanticTokensLegend,
    pub full: bool,
    pub range: bool,
}

#[derive(Debug, Serialize)]
pub struct SemanticTokens {
    pub data: Vec<u32>,
}

// ─────────────────────────── initialize ───────────────────────────

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct InitializeResult {
    pub capabilities: ServerCapabilities,
    pub server_info: ServerInfo,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ServerInfo {
    pub name: &'static str,
    pub version: &'static str,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ServerCapabilities {
    pub text_document_sync: TextDocumentSyncOptions,
    pub hover_provider: bool,
    pub definition_provider: bool,
    pub document_symbol_provider: bool,
    pub document_highlight_provider: bool,
    pub completion_provider: CompletionOptions,
    pub document_formatting_provider: bool,
    pub signature_help_provider: SignatureHelpOptions,
    pub references_provider: bool,
    pub rename_provider: RenameOptions,
    pub code_action_provider: CodeActionOptions,
    pub semantic_tokens_provider: SemanticTokensOptions,
    pub position_encoding: &'static str,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct TextDocumentSyncOptions {
    pub open_close: bool,
    /// 1 = Full (LSP TextDocumentSyncKind).
    pub change: u8,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CompletionOptions {
    pub trigger_characters: &'static [&'static str],
    pub resolve_provider: bool,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SignatureHelpOptions {
    pub trigger_characters: &'static [&'static str],
    pub retrigger_characters: &'static [&'static str],
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct RenameOptions {
    pub prepare_provider: bool,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CodeActionOptions {
    pub code_action_kinds: &'static [&'static str],
}

/// Build the server capability set advertised on `initialize`.
pub fn server_capabilities() -> InitializeResult {
    InitializeResult {
        capabilities: ServerCapabilities {
            text_document_sync: TextDocumentSyncOptions {
                open_close: true,
                change: 1, // Full
            },
            hover_provider: true,
            definition_provider: true,
            document_symbol_provider: true,
            document_highlight_provider: true,
            completion_provider: CompletionOptions {
                trigger_characters: &["."],
                resolve_provider: false,
            },
            document_formatting_provider: true,
            signature_help_provider: SignatureHelpOptions {
                trigger_characters: &["(", ","],
                retrigger_characters: &[","],
            },
            references_provider: true,
            rename_provider: RenameOptions {
                prepare_provider: true,
            },
            code_action_provider: CodeActionOptions {
                code_action_kinds: &["quickfix"],
            },
            semantic_tokens_provider: SemanticTokensOptions {
                legend: SemanticTokensLegend {
                    // Must stay aligned with analysis::SEMANTIC_TOKEN_TYPES.
                    token_types: &[
                        "function",
                        "type",
                        "variable",
                        "keyword",
                        "parameter",
                        "property",
                        "string",
                        "number",
                        "comment",
                        // ADT constructors (Ok, Some, …). Prefer `constant` over
                        // `enumMember`: Zed maps enumMember→variant, and One Dark
                        // paints variant the same as function.
                        "constant",
                        // Module binder in `list.append` / import `as list`.
                        // Not `namespace`: One Light equates namespace to variable.
                        "variable.special",
                    ],
                    token_modifiers: &[],
                },
                full: true,
                range: false,
            },
            position_encoding: "utf-16",
        },
        server_info: ServerInfo {
            name: "ono-lsp",
            version: env!("CARGO_PKG_VERSION"),
        },
    }
}

// ─────────────────────────── helpers ───────────────────────────

pub fn params_as<T: for<'de> Deserialize<'de>>(params: Value) -> Result<T, String> {
    serde_json::from_value(params).map_err(|e| format!("invalid params: {e}"))
}

// ─────────────────────────── UTF-16 positions ───────────────────────────

/// Convert a validated byte offset to an LSP Position (UTF-16 columns).
pub fn byte_to_position(text: &str, byte: u32) -> Position {
    let byte = (byte as usize).min(text.len());
    // Snap back to a char boundary if needed (defensive).
    let byte = prev_char_boundary(text, byte);
    let line_start = match text[..byte].rfind('\n') {
        Some(i) => i + 1,
        None => 0,
    };
    let line = text[..line_start].bytes().filter(|&b| b == b'\n').count() as u32;
    let character = utf16_len(&text[line_start..byte]) as u32;
    Position { line, character }
}

/// Convert an LSP Position to a byte offset, or `None` if out of range.
pub fn position_to_byte(text: &str, pos: Position) -> Option<u32> {
    let mut line = 0u32;
    let mut line_start = 0usize;
    for (i, b) in text.bytes().enumerate() {
        if line == pos.line {
            break;
        }
        if b == b'\n' {
            line += 1;
            line_start = i + 1;
        }
    }
    if line != pos.line {
        // Position past last line: allow only empty trailing line at EOF.
        if pos.line == line && pos.character == 0 && line_start == text.len() {
            return Some(text.len() as u32);
        }
        // If the file ends without a final newline, `line` is the last line
        // index only when we never advanced past it. Fall through when equal.
        if line != pos.line {
            return None;
        }
    }
    let line_end = text[line_start..]
        .find('\n')
        .map(|i| line_start + i)
        .unwrap_or(text.len());
    let line_text = &text[line_start..line_end];
    let mut utf16_col = 0u32;
    for (byte_off, ch) in line_text.char_indices() {
        if utf16_col == pos.character {
            return Some((line_start + byte_off) as u32);
        }
        let w = ch.len_utf16() as u32;
        if utf16_col + w > pos.character {
            // Position landed inside a surrogate pair — clamp to char start.
            return Some((line_start + byte_off) as u32);
        }
        utf16_col += w;
    }
    if utf16_col >= pos.character {
        // End of line (or past end: clamp to line end).
        return Some(line_end as u32);
    }
    None
}

/// Span (byte start/end) → LSP Range.
pub fn span_to_range(text: &str, start: u32, end: u32) -> Range {
    let start = start.min(end);
    Range {
        start: byte_to_position(text, start),
        end: byte_to_position(text, end),
    }
}

fn utf16_len(s: &str) -> usize {
    s.chars().map(|c| c.len_utf16()).sum()
}

fn prev_char_boundary(text: &str, mut i: usize) -> usize {
    if i >= text.len() {
        return text.len();
    }
    while i > 0 && !text.is_char_boundary(i) {
        i -= 1;
    }
    i
}

#[cfg(test)]
mod framing_tests {
    use super::*;
    use std::io::Cursor;

    #[test]
    fn round_trip_message() {
        let body = br#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}"#;
        let mut buf = Vec::new();
        write_message(&mut buf, body).unwrap();
        let mut cursor = Cursor::new(buf);
        let got = read_message(&mut cursor).unwrap().unwrap();
        assert_eq!(got, body);
    }

    #[test]
    fn eof_before_header_is_none() {
        let mut cursor = Cursor::new(Vec::<u8>::new());
        assert!(read_message(&mut cursor).unwrap().is_none());
    }

    #[test]
    fn utf16_emoji_column() {
        // "a👍b" — thumbs-up is one Unicode scalar, two UTF-16 code units.
        let text = "a👍b\n";
        assert_eq!(
            byte_to_position(text, 0),
            Position {
                line: 0,
                character: 0
            }
        );
        // 'a' is 1 byte → col 1
        assert_eq!(
            byte_to_position(text, 1),
            Position {
                line: 0,
                character: 1
            }
        );
        // after emoji (4 UTF-8 bytes) → col 1+2 = 3
        let after_emoji = 1 + "👍".len();
        assert_eq!(
            byte_to_position(text, after_emoji as u32),
            Position {
                line: 0,
                character: 3
            }
        );
        assert_eq!(
            position_to_byte(
                text,
                Position {
                    line: 0,
                    character: 3
                }
            ),
            Some(after_emoji as u32)
        );
    }
}
