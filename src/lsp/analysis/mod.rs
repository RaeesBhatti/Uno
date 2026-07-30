//! Per-document and multi-file analysis for LSP features.
//!
//! Open `.ono` buffers are typechecked together via `check::check_files` so
//! imports between them resolve. Disk-only dependencies still load through
//! the module graph. References / rename walk open buffers (and disk sources
//! already loaded by import resolution when available as open text).

mod actions;
mod highlights;
mod semantic;
mod symbols;

use std::collections::HashMap;
use std::path::PathBuf;

use crate::ast::{
    self, Block, BlockItem, Decl, Expr, ExprKind, FunctionDecl, LetLhs, Module, Pattern,
    PatternKind, TypeExpr, TypeExprKind,
};
use crate::check::{self, CheckFileInput};
use crate::diag::{Code, Diagnostic as OnoDiagnostic, FileId, SourceFile, SourceFileInput};
use crate::fmt;
use crate::lexer;
use crate::parser;

use super::protocol::{
    CompletionItem, CompletionItemKind, Diagnostic, DiagnosticSeverity, DocumentSymbol, Hover,
    Location, MarkupContent, ParameterInformation, Position, Range, SignatureHelp,
    SignatureInformation, SymbolKind, TextEdit, byte_to_position, position_to_byte, span_to_range,
};

pub use actions::code_actions;
pub use highlights::document_highlights;
pub use semantic::semantic_tokens_full;
pub use symbols::{prepare_rename, references, rename};

// SEMANTIC_TOKEN_TYPES lives in `semantic` and is mirrored in
// `protocol::server_capabilities` legend (same order).

// ─────────────────────────── document store ───────────────────────────

#[derive(Debug, Clone)]
pub struct Document {
    pub uri: String,
    pub version: i32,
    pub text: String,
}

#[derive(Debug, Default)]
pub struct DocumentStore {
    docs: HashMap<String, Document>,
}

impl DocumentStore {
    pub fn new() -> Self {
        DocumentStore {
            docs: HashMap::new(),
        }
    }

    pub fn open(&mut self, uri: String, version: i32, text: String) {
        self.docs
            .insert(uri.clone(), Document { uri, version, text });
    }

    pub fn change_full(&mut self, uri: &str, version: i32, text: String) -> bool {
        if let Some(doc) = self.docs.get_mut(uri) {
            doc.version = version;
            doc.text = text;
            true
        } else {
            false
        }
    }

    pub fn close(&mut self, uri: &str) -> bool {
        self.docs.remove(uri).is_some()
    }

    pub fn get(&self, uri: &str) -> Option<&Document> {
        self.docs.get(uri)
    }

    /// Snapshot of all open documents (stable URI order for deterministic checks).
    pub fn documents(&self) -> Vec<&Document> {
        let mut docs: Vec<&Document> = self.docs.values().collect();
        docs.sort_by(|a, b| a.uri.cmp(&b.uri));
        docs
    }

    pub fn is_empty(&self) -> bool {
        self.docs.is_empty()
    }
}

// ─────────────────────────── path from URI ───────────────────────────

/// Best-effort `file://` URI → filesystem path string for checker module keys.
pub fn path_from_uri(uri: &str) -> String {
    if let Some(rest) = uri.strip_prefix("file://") {
        // file:///Users/foo → /Users/foo ; file://localhost/Users → /Users
        let path = if rest.starts_with('/') {
            rest.to_string()
        } else if let Some(slash) = rest.find('/') {
            rest[slash..].to_string()
        } else {
            rest.to_string()
        };
        // Percent-decode common escapes (spaces).
        percent_decode(&path)
    } else {
        uri.to_string()
    }
}

fn percent_decode(s: &str) -> String {
    let bytes = s.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'%' && i + 2 < bytes.len() {
            if let (Some(hi), Some(lo)) = (from_hex(bytes[i + 1]), from_hex(bytes[i + 2])) {
                out.push((hi << 4) | lo);
                i += 3;
                continue;
            }
        }
        out.push(bytes[i]);
        i += 1;
    }
    String::from_utf8_lossy(&out).into_owned()
}

fn from_hex(b: u8) -> Option<u8> {
    match b {
        b'0'..=b'9' => Some(b - b'0'),
        b'a'..=b'f' => Some(b - b'a' + 10),
        b'A'..=b'F' => Some(b - b'A' + 10),
        _ => None,
    }
}

// ─────────────────────────── multi-file diagnostics ───────────────────────────

/// Diagnostics for every open document, using the workspace module graph.
///
/// All open `.ono` buffers are passed to `check::check_files` so cross-buffer
/// imports resolve. Diagnostics belonging to non-open (disk-loaded) modules
/// are dropped — the client only has open URIs.
pub fn publishable_diagnostics_workspace(
    store: &DocumentStore,
) -> Vec<(String, i32, Vec<Diagnostic>)> {
    let docs = store.documents();
    if docs.is_empty() {
        return Vec::new();
    }

    let mut inputs = Vec::with_capacity(docs.len());
    let mut file_id_to_uri: HashMap<u32, (String, i32, String)> = HashMap::new();
    for (i, doc) in docs.iter().enumerate() {
        let path_str = path_from_uri(&doc.uri);
        let path = PathBuf::from(&path_str);
        let file_id = FileId(i as u32);
        file_id_to_uri.insert(i as u32, (doc.uri.clone(), doc.version, doc.text.clone()));
        inputs.push(CheckFileInput {
            path,
            display_name: PathBuf::from(&path_str).into_os_string(),
            text: doc.text.clone(),
            file_id,
        });
    }

    let result = check::check_files(inputs);
    let mut by_file: HashMap<u32, Vec<Diagnostic>> = HashMap::new();
    for d in result.diagnostics() {
        let Some((uri, _ver, text)) = file_id_to_uri.get(&d.span.file.0) else {
            // Disk-loaded dependency diagnostic — no open buffer to attach to.
            continue;
        };
        let _ = uri;
        by_file
            .entry(d.span.file.0)
            .or_default()
            .push(ono_diag_to_lsp(text, d));
    }

    let mut out = Vec::with_capacity(docs.len());
    for (i, doc) in docs.iter().enumerate() {
        let diags = by_file.remove(&(i as u32)).unwrap_or_default();
        out.push((doc.uri.clone(), doc.version, diags));
    }
    out
}

/// Single-document diagnostics (fallback / tests). Prefer workspace when a store is available.
pub fn publishable_diagnostics(doc: &Document) -> Vec<Diagnostic> {
    let path = path_from_uri(&doc.uri);
    let result = check::check_source(&path, &doc.text);
    result
        .diagnostics()
        .iter()
        .map(|d| ono_diag_to_lsp(&doc.text, d))
        .collect()
}

fn ono_diag_to_lsp(text: &str, d: &OnoDiagnostic) -> Diagnostic {
    let mut message = d.message.clone();
    if let Some(hint) = &d.hint {
        message.push_str("\nhelp: ");
        message.push_str(hint);
    }
    let data = d.hint.as_ref().map(|hint| {
        serde_json::json!({
            "hint": hint,
            "code": d.code.as_str(),
        })
    });
    Diagnostic {
        range: span_to_range(text, d.span.start, d.span.end),
        severity: severity_for_code(d.code),
        code: d.code.as_str().to_string(),
        source: "ono".into(),
        message,
        data,
    }
}

fn severity_for_code(_code: Code) -> DiagnosticSeverity {
    // All ono diagnostics are errors today (no warning Code variants).
    DiagnosticSeverity::Error
}

// ─────────────────────────── formatting ───────────────────────────

pub fn format_document(doc: &Document) -> Result<Vec<TextEdit>, String> {
    let path = path_from_uri(&doc.uri);
    let file = SourceFile::new(SourceFileInput {
        id: FileId(0),
        name: PathBuf::from(&path).into_os_string(),
        text: doc.text.clone(),
    })
    .map_err(|e| format!("cannot load source: {e}"))?;

    let lexed = lexer::lex(&file);
    if !lexed.diagnostics().is_empty() {
        return Err(format!(
            "cannot format: {} lex diagnostic(s)",
            lexed.diagnostics().len()
        ));
    }
    let parsed = parser::parse(&file, lexed).map_err(|e| format!("cannot format: {e}"))?;
    if !parsed.diagnostics().is_empty() {
        return Err(format!(
            "cannot format: {} parse diagnostic(s)",
            parsed.diagnostics().len()
        ));
    }
    let formatted = fmt::format(&file, &parsed).map_err(|e| format!("cannot format: {e}"))?;
    let new_text = formatted.source().as_str();
    if new_text == doc.text {
        return Ok(Vec::new());
    }
    // Whole-document replace (full sync).
    let end = byte_to_position(&doc.text, doc.text.len() as u32);
    Ok(vec![TextEdit {
        range: Range {
            start: Position {
                line: 0,
                character: 0,
            },
            end,
        },
        new_text: new_text.to_string(),
    }])
}

// ─────────────────────────── parse helper ───────────────────────────

pub(crate) struct ParsedDoc {
    pub(crate) module: Module,
}

pub(crate) fn try_parse(doc: &Document) -> Option<ParsedDoc> {
    let path = path_from_uri(&doc.uri);
    let file = SourceFile::new(SourceFileInput {
        id: FileId(0),
        name: PathBuf::from(&path).into_os_string(),
        text: doc.text.clone(),
    })
    .ok()?;
    let lexed = lexer::lex(&file);
    if !lexed.diagnostics().is_empty() {
        return None;
    }
    let parsed = parser::parse(&file, lexed).ok()?;
    // Allow partial parse products with diagnostics — still useful for symbols.
    Some(ParsedDoc {
        module: parsed.module().clone(),
    })
}

// ─────────────────────────── identifier at position ───────────────────────────

#[derive(Debug, Clone)]
pub(crate) struct IdentAt {
    pub(crate) name: String,
    /// Byte range of the identifier.
    pub(crate) start: u32,
    pub(crate) end: u32,
}

pub(crate) fn ident_at(text: &str, byte: u32) -> Option<IdentAt> {
    let bytes = text.as_bytes();
    let len = bytes.len();
    if len == 0 {
        return None;
    }
    let mut i = (byte as usize).min(len);
    if i == len {
        i = len - 1;
    }
    // If on a non-ident char, try the previous char (cursor often after name).
    if !is_ident_byte(bytes[i]) {
        if i > 0 && is_ident_byte(bytes[i - 1]) {
            i -= 1;
        } else {
            return None;
        }
    }
    let mut start = i;
    while start > 0 && is_ident_byte(bytes[start - 1]) {
        start -= 1;
    }
    let mut end = i + 1;
    while end < len && is_ident_byte(bytes[end]) {
        end += 1;
    }
    // Snap to char boundaries.
    while start < len && !text.is_char_boundary(start) {
        start += 1;
    }
    while end > 0 && !text.is_char_boundary(end) {
        end -= 1;
    }
    if start >= end {
        return None;
    }
    let name = text[start..end].to_string();
    if name.is_empty() || name.chars().all(|c| c.is_ascii_digit()) {
        return None;
    }
    Some(IdentAt {
        name,
        start: start as u32,
        end: end as u32,
    })
}

fn is_ident_byte(b: u8) -> bool {
    b.is_ascii_alphanumeric() || b == b'_'
}

// ─────────────────────────── hover ───────────────────────────

const KEYWORD_DOCS: &[(&str, &str)] = &[
    ("let", "Bind a name or irrefutable pattern."),
    ("function", "Declare a labeled-parameter function."),
    ("type", "Declare an ADT or abstract type."),
    ("export", "Mark a declaration as exported from this module."),
    (
        "import",
        "Import another module or named types/constructors.",
    ),
    ("as", "Rename an import or bind a pattern alias."),
    ("if", "Conditional expression."),
    ("else", "Alternate branch of `if`."),
    ("match", "Pattern match expression."),
    (
        "return",
        "Early return from the enclosing function (`Never`).",
    ),
    (
        "produce",
        "Yield a value from an expression block (`{ … }`), including braced match arms and `if`/`else` arms (`Never` locally).",
    ),
    ("async", "Mark a function or test as asynchronous (`Task`)."),
    ("await", "Await a `Task`, yielding `Result`."),
    ("try", "Unwrap a `Result`, or early-return `Err` (R-TRY)."),
    ("extern", "Declare foreign function bindings."),
    (
        "test",
        "Declare a test block (type-checked, not run by `ono`).",
    ),
    ("panic", "Abort with a message (`Never`)."),
    ("inspect", "Render any value as `String`."),
    ("true", "Boolean true."),
    ("false", "Boolean false."),
    (
        "void",
        "Unit type and sole unit value — empty success / no payload (`Result<void, E>`, `Ok(void)`).",
    ),
];

/// Single-document hover (no multi-file import resolution).
#[allow(dead_code)]
pub fn hover(doc: &Document, position: Position) -> Option<Hover> {
    hover_in_workspace(None, doc, position)
}

/// Hover with multi-file typecheck when a document store is available.
pub fn hover_in_workspace(
    store: Option<&DocumentStore>,
    doc: &Document,
    position: Position,
) -> Option<Hover> {
    let byte = position_to_byte(&doc.text, position)?;
    let ident = ident_at(&doc.text, byte)?;
    let range = Some(span_to_range(&doc.text, ident.start, ident.end));
    // Type entries use half-open `[start, end)`. Cursors often sit *after* the
    // last character of a token (exclusive end). `ident_at` snaps left into the
    // identifier, but the raw cursor byte is still outside the type span — so
    // probe a byte guaranteed to lie inside the ident (and its type entry).
    let type_probe = if byte >= ident.end {
        ident.end.saturating_sub(1).max(ident.start)
    } else if byte < ident.start {
        ident.start
    } else {
        byte
    };

    if let Some((_, doc_line)) = KEYWORD_DOCS.iter().find(|(k, _)| *k == ident.name) {
        return Some(Hover {
            contents: MarkupContent {
                kind: "markdown",
                value: format!("**{}** — {}", ident.name, doc_line),
            },
            range,
        });
    }

    // Prefer full top-level declarations (types with fields, function signatures).
    // Type-at alone would show only `Response` for a type annotation.
    if let Some(parsed) = try_parse(doc) {
        if let Some(info) = hover_from_module(&parsed.module, &ident.name) {
            return Some(Hover {
                contents: MarkupContent {
                    kind: "markdown",
                    value: info,
                },
                range,
            });
        }
        // Imported modules (`string` in `string.length`) — not a value type.
        if let Some(info) = hover_imported_module(&parsed.module, &ident.name) {
            return Some(Hover {
                contents: MarkupContent {
                    kind: "markdown",
                    value: info,
                },
                range,
            });
        }
    }

    // Checker type-at-position for locals, params, and other uses.
    if let Some(value) =
        hover_type_at(store, doc, type_probe, &ident.name, ident.start, ident.end)
    {
        return Some(Hover {
            contents: MarkupContent {
                kind: "markdown",
                value,
            },
            range,
        });
    }

    // Fallback: show the bare identifier.
    Some(Hover {
        contents: MarkupContent {
            kind: "markdown",
            value: format!("`{}`", ident.name),
        },
        range,
    })
}

/// Run typecheck and look up the tightest type entry at `byte`.
fn hover_type_at(
    store: Option<&DocumentStore>,
    doc: &Document,
    byte: u32,
    ident_name: &str,
    ident_start: u32,
    ident_end: u32,
) -> Option<String> {
    let path_str = path_from_uri(&doc.uri);
    let result = match store {
        Some(store) if !store.is_empty() => {
            let docs = store.documents();
            let mut inputs = Vec::with_capacity(docs.len());
            for (i, d) in docs.iter().enumerate() {
                let p = path_from_uri(&d.uri);
                inputs.push(CheckFileInput {
                    path: PathBuf::from(&p),
                    display_name: PathBuf::from(&p).into_os_string(),
                    text: d.text.clone(),
                    file_id: FileId(i as u32),
                });
            }
            check::check_files(inputs)
        }
        _ => check::check_source(&path_str, &doc.text),
    };

    // Module keys use normalize_path_key; try several path forms.
    let module_key = check::module_key_for(std::path::Path::new(&path_str));
    let type_info = result
        .type_info_for(&module_key)
        .or_else(|| result.type_info_for(&path_str))
        .unwrap_or_else(|| result.type_info());

    let ident_width = ident_end.saturating_sub(ident_start).max(1);
    let covering: Vec<_> = type_info
        .entries()
        .iter()
        .filter(|e| e.start <= byte && byte < e.end)
        .collect();

    // Prefer entries that name this identifier (bindings / module heads / field names).
    let named: Vec<_> = covering
        .iter()
        .copied()
        .filter(|e| e.name.as_deref() == Some(ident_name))
        .collect();

    // If nothing is named for this ident, only use spans that roughly match the
    // identifier width — never steal the surrounding call's type (`Int` for
    // `string` in `string.length(...)`).
    let pool: Vec<_> = if !named.is_empty() {
        named
    } else {
        covering
            .iter()
            .copied()
            .filter(|e| {
                let w = e.end.saturating_sub(e.start);
                w <= ident_width.saturating_mul(2).saturating_add(2)
            })
            .collect()
    };

    let entry = pool.into_iter().min_by(|a, b| {
        let wa = a.end.saturating_sub(a.start);
        let wb = b.end.saturating_sub(b.start);
        wa.cmp(&wb)
    })?;

    // Module markers → import hover (not a value type).
    if let Some(path) = entry.ty.module_marker_path() {
        return Some(format_module_hover(ident_name, path));
    }

    let ty_str = entry.display_pretty();
    let value = match &entry.name {
        Some(n) => format!("```ono\n{n}: {ty_str}\n```"),
        None => format!("```ono\n{ty_str}\n```"),
    };
    Some(value)
}

/// Hover for an imported module binder (`string` from `import "ono:string"`).
fn hover_imported_module(module: &Module, name: &str) -> Option<String> {
    use crate::ast::ImportKind;
    for imp in &module.imports {
        let binder = match &imp.kind {
            ImportKind::Plain => check::import_binding_name(imp),
            ImportKind::Alias(n) => Some(n.name.clone()),
            ImportKind::Named(_) => None,
        };
        if binder.as_deref() == Some(name) {
            return Some(format_module_hover(name, &imp.path.value));
        }
    }
    None
}

fn format_module_hover(binder: &str, import_path: &str) -> String {
    // Prefer the written scheme path when available; else map internal keys.
    let shown = if import_path.contains(':') {
        import_path.to_string()
    } else if let Some(rest) = import_path.strip_prefix("std/ono/") {
        format!("ono:{rest}")
    } else if let Some(rest) = import_path.strip_prefix("std/web/") {
        format!("web:{rest}")
    } else if let Some(rest) = import_path.strip_prefix("std/nodejs/") {
        format!("nodejs:{rest}")
    } else if let Some(rest) = import_path.strip_prefix("std/") {
        // legacy flat std/
        format!("ono:{rest}")
    } else if let Some(rest) = import_path.strip_prefix("web/") {
        format!("web:{rest}")
    } else if let Some(rest) = import_path.strip_prefix("nodejs/") {
        format!("nodejs:{rest}")
    } else {
        import_path.to_string()
    };
    format!("```ono\nimport \"{shown}\"\n```\n\nmodule `{binder}`")
}

fn hover_from_module(module: &Module, name: &str) -> Option<String> {
    for decl in &module.decls {
        match decl {
            Decl::Function(f) if f.name.name == name => {
                return Some(format_function_hover(f));
            }
            Decl::TypeAdt(t) if t.name.name == name => {
                return Some(format_type_adt_hover(t));
            }
            Decl::TypeAbstract(t) if t.name.name == name => {
                return Some(format!(
                    "```ono\ntype {} = {}\n```",
                    t.name.name,
                    type_expr_display(&t.underlying)
                ));
            }
            Decl::TypeSubset(t) if t.name.name == name => {
                return Some(format_type_subset_hover(t));
            }
            // Module / local `let`: skip here — `hover_type_at` supplies inferred
            // or annotated types from type_info (bare `let name` is not useful).
            Decl::TypeAdt(t) => {
                for ctor in &t.ctors {
                    if ctor.name.name == name {
                        return Some(format!(
                            "```ono\n// constructor of {}\n{}\n```",
                            t.name.name,
                            format_ctor(ctor)
                        ));
                    }
                }
            }
            Decl::TypeSubset(t) => {
                // Hover on a listed ctor name still points at the subset decl.
                for c in &t.ctors {
                    if c.name == name {
                        return Some(format_type_subset_hover(t));
                    }
                }
            }
            Decl::Extern(e) => {
                for f in &e.fns {
                    let ono_name = f
                        .rename
                        .as_ref()
                        .map(|r| r.name.as_str())
                        .unwrap_or(f.foreign_name.name.as_str());
                    if ono_name == name {
                        return Some(format!(
                            "```ono\nextern fn {}(...): {}\n```",
                            ono_name,
                            type_expr_display(&f.return_type)
                        ));
                    }
                }
            }
            _ => {}
        }
    }
    None
}

fn format_type_subset_hover(t: &ast::TypeSubsetDecl) -> String {
    let mut s = String::from("```ono\n");
    if t.export {
        s.push_str("export ");
    }
    s.push_str("type ");
    s.push_str(&t.name.name);
    s.push_str(" = { ");
    for (i, c) in t.ctors.iter().enumerate() {
        if i > 0 {
            s.push_str(", ");
        }
        s.push_str(&c.name);
    }
    s.push_str(" } of ");
    s.push_str(&type_expr_display(&t.parent));
    s.push_str("\n```");
    if !t.doc.is_empty() {
        s.push_str("\n\n");
        for line in &t.doc {
            s.push_str(line.text.trim_start_matches('/').trim());
            s.push('\n');
        }
    }
    s.push_str("\n_ADT constructor subset (R-ADT-SUBSET)._");
    s
}

fn format_type_adt_hover(t: &ast::TypeAdtDecl) -> String {
    let mut s = String::from("```ono\n");
    if t.export {
        s.push_str("export ");
    }
    s.push_str("type ");
    s.push_str(&t.name.name);
    if !t.generics.is_empty() {
        s.push('<');
        for (i, g) in t.generics.iter().enumerate() {
            if i > 0 {
                s.push_str(", ");
            }
            s.push_str(&g.name);
        }
        s.push('>');
    }
    s.push_str(" = ");
    for (i, ctor) in t.ctors.iter().enumerate() {
        if i > 0 {
            s.push_str(" | ");
        }
        s.push_str(&format_ctor(ctor));
    }
    s.push_str("\n```");
    if !t.doc.is_empty() {
        s.push_str("\n\n");
        for line in &t.doc {
            s.push_str(&line.text);
            s.push('\n');
        }
    }
    s
}

fn format_ctor(ctor: &ast::Ctor) -> String {
    match &ctor.kind {
        ast::CtorKind::Nullary => ctor.name.name.clone(),
        ast::CtorKind::Payload(ty) => {
            format!("{}({})", ctor.name.name, type_expr_display(ty))
        }
        ast::CtorKind::Shape(fields) => {
            let parts: Vec<String> = fields
                .iter()
                .map(|f| format!("{}: {}", f.name.name, type_expr_display(&f.ty)))
                .collect();
            format!("{}({})", ctor.name.name, parts.join(", "))
        }
    }
}

fn format_function_hover(f: &FunctionDecl) -> String {
    let mut s = String::from("```ono\n");
    if f.export {
        s.push_str("export ");
    }
    if f.is_async {
        s.push_str("async ");
    }
    s.push_str("function ");
    s.push_str(&f.name.name);
    if !f.generics.is_empty() {
        s.push('<');
        for (i, g) in f.generics.iter().enumerate() {
            if i > 0 {
                s.push_str(", ");
            }
            s.push_str(&g.name);
        }
        s.push('>');
    }
    s.push('(');
    for (i, p) in f.params.iter().enumerate() {
        if i > 0 {
            s.push_str(", ");
        }
        s.push_str(&p.label.name);
        s.push_str(": ");
        s.push_str(&type_expr_display(&p.ty));
    }
    s.push(')');
    if let Some(ret) = &f.return_type {
        s.push_str(": ");
        s.push_str(&type_expr_display(ret));
    }
    s.push_str("\n```");
    if !f.doc.is_empty() {
        s.push_str("\n\n");
        for line in &f.doc {
            s.push_str(&line.text);
            s.push('\n');
        }
    }
    s
}

pub(crate) fn type_expr_display(t: &TypeExpr) -> String {
    match &t.kind {
        TypeExprKind::Void => "void".into(),
        TypeExprKind::Named { name, args } => {
            if args.is_empty() {
                name.name.clone()
            } else {
                let inner: Vec<String> = args.iter().map(type_expr_display).collect();
                format!("{}<{}>", name.name, inner.join(", "))
            }
        }
        TypeExprKind::Record(fields) => {
            // Parsed for recovery; illegal as a type (R-RECORD-VALUE-ONLY / E0632).
            let parts: Vec<String> = fields
                .iter()
                .map(|f| format!("{}: {}", f.name.name, type_expr_display(&f.ty)))
                .collect();
            format!(
                "{{ {} }} /* illegal type — use a named shape */",
                parts.join(", ")
            )
        }
        TypeExprKind::Function { params, ret } => {
            let ps: Vec<String> = params.iter().map(type_expr_display).collect();
            format!("({}) => {}", ps.join(", "), type_expr_display(ret))
        }
    }
}

// ─────────────────────────── definition ───────────────────────────

/// Single-document go-to-definition (current file only).
pub fn definition(doc: &Document, position: Position) -> Option<Location> {
    definition_in_workspace(None, doc, position)
}

/// Go-to-definition across open buffers and on-disk `ono:` / `nodejs:` packages.
///
/// Resolves:
/// - local functions / types / ctors / params / lets / match bindings
/// - `mod.export` (e.g. `list.map` → `lib/std/ono/list.ono`)
/// - bare imported names when the defining module is open or under `lib/`
pub fn definition_in_workspace(
    store: Option<&DocumentStore>,
    doc: &Document,
    position: Position,
) -> Option<Location> {
    let byte = position_to_byte(&doc.text, position)?;
    let ident = ident_at(&doc.text, byte)?;

    // `list.map` / `dict.from` — jump to the export in the bound module.
    if let Some(base) = member_base_name(&doc.text, &ident) {
        if let Some(loc) = definition_of_module_member(store, doc, &base, &ident.name) {
            return Some(loc);
        }
        // Shape field: `e.key` → field name on the type definition.
        if let Some(loc) = definition_of_shape_field(store, doc, &base, &ident.name, ident.start) {
            return Some(loc);
        }
    }

    // Local definition in this file.
    if let Some(parsed) = try_parse(doc) {
        if let Some(span) = find_def_span(&parsed.module, &ident.name) {
            return Some(Location {
                uri: doc.uri.clone(),
                range: span_to_range(&doc.text, span.0, span.1),
            });
        }
        // Named import / plain import binder → defining module (file or export).
        if let Some(loc) = definition_via_import(store, doc, &parsed.module, &ident.name) {
            return Some(loc);
        }
    }

    // Other open buffers: exported symbol with this name.
    if let Some(store) = store {
        for other in store.documents() {
            if other.uri == doc.uri {
                continue;
            }
            let Some(parsed) = try_parse(other) else {
                continue;
            };
            if let Some(span) = find_export_def_span(&parsed.module, &ident.name) {
                return Some(Location {
                    uri: other.uri.clone(),
                    range: span_to_range(&other.text, span.0, span.1),
                });
            }
        }
    }

    None
}

/// Identifier immediately before `.` / `?.` when `ident` is the member name.
fn member_base_name(text: &str, ident: &IdentAt) -> Option<String> {
    let b = text.as_bytes();
    let mut i = ident.start as usize;
    while i > 0 && b[i - 1].is_ascii_whitespace() {
        i -= 1;
    }
    if i == 0 || b[i - 1] != b'.' {
        return None;
    }
    i -= 1;
    if i > 0 && b[i - 1] == b'?' {
        i -= 1;
    }
    while i > 0 && b[i - 1].is_ascii_whitespace() {
        i -= 1;
    }
    let end = i;
    let mut start = i;
    while start > 0 && is_ident_byte(b[start - 1]) {
        start -= 1;
    }
    if start == end {
        return None;
    }
    Some(text[start..end].to_string())
}

fn definition_of_module_member(
    store: Option<&DocumentStore>,
    doc: &Document,
    module_binder: &str,
    export_name: &str,
) -> Option<Location> {
    let parsed = try_parse(doc)?;
    let import_path = import_path_for_binder(&parsed.module, module_binder)?;
    let from_key = check::module_key_for(std::path::Path::new(&path_from_uri(&doc.uri)));
    let dep_key = check::resolve_import_path(&from_key, &import_path);
    location_of_export(store, &dep_key, export_name)
}

fn import_path_for_binder(module: &Module, binder: &str) -> Option<String> {
    use crate::ast::ImportKind;
    for imp in &module.imports {
        match &imp.kind {
            ImportKind::Plain => {
                if check::import_binding_name(imp).as_deref() == Some(binder) {
                    return Some(imp.path.value.clone());
                }
            }
            ImportKind::Alias(a) if a.name == binder => {
                return Some(imp.path.value.clone());
            }
            ImportKind::Named(_) => {}
            ImportKind::Alias(_) => {}
        }
    }
    None
}

fn definition_via_import(
    store: Option<&DocumentStore>,
    doc: &Document,
    module: &Module,
    name: &str,
) -> Option<Location> {
    use crate::ast::ImportKind;
    // Named import `{ type Foo, Bar }` → defining module export.
    for imp in &module.imports {
        if let ImportKind::Named(items) = &imp.kind {
            for item in items {
                let n = match item {
                    ast::ImportItem::Type(n) | ast::ImportItem::Ctor(n) => n.name.as_str(),
                };
                if n == name {
                    let from_key =
                        check::module_key_for(std::path::Path::new(&path_from_uri(&doc.uri)));
                    let dep_key = check::resolve_import_path(&from_key, &imp.path.value);
                    return location_of_export(store, &dep_key, name);
                }
            }
        }
    }
    // Bare module binder (`list` in `import "ono:list"`) → package file.
    if let Some(import_path) = import_path_for_binder(module, name) {
        let from_key = check::module_key_for(std::path::Path::new(&path_from_uri(&doc.uri)));
        let dep_key = check::resolve_import_path(&from_key, &import_path);
        return location_of_module_file(store, &dep_key);
    }
    None
}

fn location_of_export(
    store: Option<&DocumentStore>,
    dep_key: &str,
    export_name: &str,
) -> Option<Location> {
    // Open buffers first.
    if let Some(store) = store {
        for other in store.documents() {
            let other_key = check::module_key_for(std::path::Path::new(&path_from_uri(&other.uri)));
            if other_key != dep_key && !uri_matches_module_key(&other.uri, dep_key) {
                continue;
            }
            let Some(parsed) = try_parse(other) else {
                continue;
            };
            if let Some(span) = find_export_def_span(&parsed.module, export_name) {
                return Some(Location {
                    uri: other.uri.clone(),
                    range: span_to_range(&other.text, span.0, span.1),
                });
            }
        }
    }
    // On-disk std / nodejs package.
    let path = module_key_to_source_path(dep_key)?;
    let text = std::fs::read_to_string(&path).ok()?;
    let uri = path_to_file_uri(&path);
    let doc = Document {
        uri: uri.clone(),
        version: 0,
        text,
    };
    let parsed = try_parse(&doc)?;
    let span = find_export_def_span(&parsed.module, export_name)?;
    Some(Location {
        uri,
        range: span_to_range(&doc.text, span.0, span.1),
    })
}

fn location_of_module_file(store: Option<&DocumentStore>, dep_key: &str) -> Option<Location> {
    if let Some(store) = store {
        for other in store.documents() {
            let other_key = check::module_key_for(std::path::Path::new(&path_from_uri(&other.uri)));
            if other_key == dep_key || uri_matches_module_key(&other.uri, dep_key) {
                return Some(Location {
                    uri: other.uri.clone(),
                    range: Range {
                        start: Position {
                            line: 0,
                            character: 0,
                        },
                        end: Position {
                            line: 0,
                            character: 0,
                        },
                    },
                });
            }
        }
    }
    let path = module_key_to_source_path(dep_key)?;
    Some(Location {
        uri: path_to_file_uri(&path),
        range: Range {
            start: Position {
                line: 0,
                character: 0,
            },
            end: Position {
                line: 0,
                character: 0,
            },
        },
    })
}

fn module_key_to_source_path(dep_key: &str) -> Option<PathBuf> {
    // `std/ono/list` → `$LIB/std/ono/list.ono`; filesystem keys already end in `.ono`.
    if dep_key.ends_with(".ono") {
        let p = PathBuf::from(dep_key);
        return p.is_file().then_some(p);
    }
    let root = check::lib_root()?;
    let file = root.join(format!("{dep_key}.ono"));
    file.is_file().then_some(file)
}

fn uri_matches_module_key(uri: &str, dep_key: &str) -> bool {
    let path = path_from_uri(uri);
    path.ends_with(&format!("{dep_key}.ono")) || path.contains(&format!("/{dep_key}.ono"))
}

fn path_to_file_uri(path: &std::path::Path) -> String {
    let abs = std::fs::canonicalize(path).unwrap_or_else(|_| path.to_path_buf());
    format!("file://{}", abs.display())
}

/// Jump to a shape field name on the type of `base` (e.g. `e.key` → `key` in `Entry`).
fn definition_of_shape_field(
    store: Option<&DocumentStore>,
    doc: &Document,
    base_name: &str,
    field_name: &str,
    field_byte: u32,
) -> Option<Location> {
    let _ = field_byte;
    // Typecheck to learn the type of `base_name` near the use site.
    let path_str = path_from_uri(&doc.uri);
    let result = match store {
        Some(store) if !store.is_empty() => {
            let docs = store.documents();
            let mut inputs = Vec::with_capacity(docs.len());
            for (i, d) in docs.iter().enumerate() {
                let p = path_from_uri(&d.uri);
                inputs.push(CheckFileInput {
                    path: PathBuf::from(&p),
                    display_name: PathBuf::from(&p).into_os_string(),
                    text: d.text.clone(),
                    file_id: FileId(i as u32),
                });
            }
            check::check_files(inputs)
        }
        _ => check::check_source(&path_str, &doc.text),
    };
    let module_key = check::module_key_for(std::path::Path::new(&path_str));
    let type_info = result
        .type_info_for(&module_key)
        .or_else(|| result.type_info_for(&path_str))
        .unwrap_or_else(|| result.type_info());

    // Prefer a named binding for `base_name`.
    let entry = type_info
        .entries()
        .iter()
        .filter(|e| e.name.as_deref() == Some(base_name))
        .min_by_key(|e| e.end.saturating_sub(e.start))?;

    let check::Type::Named {
        name: ty_name,
        module: home,
        ..
    } = &entry.ty
    else {
        return None;
    };
    // Confirm the field exists (and is visible).
    let fields = result.fields_for(&entry.ty, &module_key);
    if !fields.iter().any(|(n, _)| n == field_name) {
        return None;
    }

    // Same file first (local ADTs).
    if let Some(parsed) = try_parse(doc) {
        if let Some(loc) =
            shape_field_in_module(&parsed.module, &doc.text, &doc.uri, ty_name, field_name)
        {
            return Some(loc);
        }
    }

    // Locate the type ADT and the field label in source (other buffers / lib).
    location_of_shape_field_source(store, home, ty_name, field_name)
}

fn shape_field_in_module(
    parsed: &Module,
    text: &str,
    uri: &str,
    type_name: &str,
    field_name: &str,
) -> Option<Location> {
    for decl in &parsed.decls {
        if let Decl::TypeAdt(t) = decl {
            if t.name.name != type_name {
                continue;
            }
            for ctor in &t.ctors {
                if let ast::CtorKind::Shape(fields) = &ctor.kind {
                    for f in fields {
                        if f.name.name == field_name {
                            return Some(Location {
                                uri: uri.to_string(),
                                range: span_to_range(text, f.name.span.start, f.name.span.end),
                            });
                        }
                    }
                }
            }
        }
    }
    None
}

fn location_of_shape_field_source(
    store: Option<&DocumentStore>,
    home_module: &str,
    type_name: &str,
    field_name: &str,
) -> Option<Location> {
    if let Some(store) = store {
        for other in store.documents() {
            let other_key = check::module_key_for(std::path::Path::new(&path_from_uri(&other.uri)));
            if other_key != home_module && !uri_matches_module_key(&other.uri, home_module) {
                continue;
            }
            let Some(parsed) = try_parse(other) else {
                continue;
            };
            if let Some(loc) = shape_field_in_module(
                &parsed.module,
                &other.text,
                &other.uri,
                type_name,
                field_name,
            ) {
                return Some(loc);
            }
        }
    }

    let path = module_key_to_source_path(home_module)?;
    let text = std::fs::read_to_string(&path).ok()?;
    let uri = path_to_file_uri(&path);
    let doc = Document {
        uri: uri.clone(),
        version: 0,
        text,
    };
    let parsed = try_parse(&doc)?;
    shape_field_in_module(&parsed.module, &doc.text, &uri, type_name, field_name)
}

/// Exported declaration span (for cross-module jumps).
fn find_export_def_span(module: &Module, name: &str) -> Option<(u32, u32)> {
    for decl in &module.decls {
        match decl {
            Decl::Function(f) if f.export && f.name.name == name => {
                return Some((f.name.span.start, f.name.span.end));
            }
            Decl::TypeAdt(t) if t.export && t.name.name == name => {
                return Some((t.name.span.start, t.name.span.end));
            }
            Decl::TypeAbstract(t) if t.export && t.name.name == name => {
                return Some((t.name.span.start, t.name.span.end));
            }
            Decl::TypeSubset(t) if t.export && t.name.name == name => {
                return Some((t.name.span.start, t.name.span.end));
            }
            Decl::Let(l) if l.export && l.name.name == name => {
                return Some((l.name.span.start, l.name.span.end));
            }
            Decl::TypeAdt(t) if t.export => {
                for ctor in &t.ctors {
                    if ctor.name.name == name {
                        return Some((ctor.name.span.start, ctor.name.span.end));
                    }
                }
            }
            Decl::Extern(e) => {
                for f in &e.fns {
                    let (ono_name, span) = match &f.rename {
                        Some(r) => (r.name.as_str(), (r.span.start, r.span.end)),
                        None => (
                            f.foreign_name.name.as_str(),
                            (f.foreign_name.span.start, f.foreign_name.span.end),
                        ),
                    };
                    if ono_name == name {
                        return Some(span);
                    }
                }
            }
            _ => {}
        }
    }
    None
}

pub(crate) fn find_def_span(module: &Module, name: &str) -> Option<(u32, u32)> {
    for decl in &module.decls {
        match decl {
            Decl::Function(f) if f.name.name == name => {
                return Some((f.name.span.start, f.name.span.end));
            }
            Decl::TypeAdt(t) if t.name.name == name => {
                return Some((t.name.span.start, t.name.span.end));
            }
            Decl::TypeAbstract(t) if t.name.name == name => {
                return Some((t.name.span.start, t.name.span.end));
            }
            Decl::TypeSubset(t) if t.name.name == name => {
                return Some((t.name.span.start, t.name.span.end));
            }
            Decl::Let(l) if l.name.name == name => {
                return Some((l.name.span.start, l.name.span.end));
            }
            Decl::TypeAdt(t) => {
                for ctor in &t.ctors {
                    if ctor.name.name == name {
                        return Some((ctor.name.span.start, ctor.name.span.end));
                    }
                }
            }
            Decl::Extern(e) => {
                for f in &e.fns {
                    let (ono_name, span) = match &f.rename {
                        Some(r) => (r.name.as_str(), (r.span.start, r.span.end)),
                        None => (
                            f.foreign_name.name.as_str(),
                            (f.foreign_name.span.start, f.foreign_name.span.end),
                        ),
                    };
                    if ono_name == name {
                        return Some(span);
                    }
                }
            }
            Decl::Test(_) => {}
            _ => {}
        }
    }
    // Block-level lets / params: first matching name definition in the file.
    for decl in &module.decls {
        if let Decl::Function(f) = decl {
            for p in &f.params {
                if p.label.name == name {
                    return Some((p.label.span.start, p.label.span.end));
                }
            }
            if let Some(s) = find_def_in_block(&f.body, name) {
                return Some(s);
            }
        }
    }
    None
}

fn find_def_in_block(block: &Block, name: &str) -> Option<(u32, u32)> {
    for item in &block.items {
        match item {
            BlockItem::Let(l) => {
                if let Some(s) = find_def_in_lhs(&l.lhs, name) {
                    return Some(s);
                }
                if let Some(s) = find_def_in_expr(&l.value, name) {
                    return Some(s);
                }
            }
            BlockItem::Expr(e) => {
                if let Some(s) = find_def_in_expr(e, name) {
                    return Some(s);
                }
            }
        }
    }
    None
}

fn find_def_in_lhs(lhs: &LetLhs, name: &str) -> Option<(u32, u32)> {
    match lhs {
        LetLhs::Name(n) if n.name == name => Some((n.span.start, n.span.end)),
        LetLhs::Name(_) => None,
        LetLhs::Record(r) => {
            for f in &r.fields {
                match f {
                    ast::RecordFieldPattern::Pun(n) if n.name == name => {
                        return Some((n.span.start, n.span.end));
                    }
                    ast::RecordFieldPattern::Named { name: n, pattern } => {
                        if n.name == name {
                            return Some((n.span.start, n.span.end));
                        }
                        if let Some(s) = find_def_in_pattern(pattern, name) {
                            return Some(s);
                        }
                    }
                    _ => {}
                }
            }
            None
        }
        LetLhs::Ctor(c) => {
            for a in &c.args {
                match a {
                    ast::CtorPatternArg::Named { name: n, pattern } => {
                        if n.name == name {
                            return Some((n.span.start, n.span.end));
                        }
                        if let Some(s) = find_def_in_pattern(pattern, name) {
                            return Some(s);
                        }
                    }
                    ast::CtorPatternArg::Bare(p) => {
                        if let Some(s) = find_def_in_pattern(p, name) {
                            return Some(s);
                        }
                    }
                }
            }
            None
        }
    }
}

fn find_def_in_pattern(pat: &Pattern, name: &str) -> Option<(u32, u32)> {
    match &pat.kind {
        PatternKind::Binding(n) if n == name => Some((pat.span.start, pat.span.end)),
        PatternKind::As { inner, name: n } => {
            if n.name == name {
                return Some((n.span.start, n.span.end));
            }
            find_def_in_pattern(inner, name)
        }
        PatternKind::Ctor(c) => {
            for a in &c.args {
                match a {
                    ast::CtorPatternArg::Named { pattern, .. }
                    | ast::CtorPatternArg::Bare(pattern) => {
                        if let Some(s) = find_def_in_pattern(pattern, name) {
                            return Some(s);
                        }
                    }
                }
            }
            None
        }
        PatternKind::Record(r) => {
            for f in &r.fields {
                match f {
                    ast::RecordFieldPattern::Pun(n) if n.name == name => {
                        return Some((n.span.start, n.span.end));
                    }
                    ast::RecordFieldPattern::Named { pattern, .. } => {
                        if let Some(s) = find_def_in_pattern(pattern, name) {
                            return Some(s);
                        }
                    }
                    _ => {}
                }
            }
            None
        }
        PatternKind::List(l) => {
            for e in &l.elements {
                if let Some(s) = find_def_in_pattern(e, name) {
                    return Some(s);
                }
            }
            if let Some(rest) = &l.rest {
                match rest {
                    ast::ListRest::Binding(n) if n.name == name => Some((n.span.start, n.span.end)),
                    ast::ListRest::Binding(_) | ast::ListRest::Wildcard(_) => None,
                }
            } else {
                None
            }
        }
        PatternKind::Or(alts) => {
            for a in alts {
                if let Some(s) = find_def_in_pattern(a, name) {
                    return Some(s);
                }
            }
            None
        }
        _ => None,
    }
}

fn find_def_in_expr(expr: &Expr, name: &str) -> Option<(u32, u32)> {
    match &expr.kind {
        ExprKind::Block(b) => find_def_in_block(b, name),
        ExprKind::Lambda { params, body } => {
            for p in params {
                if p.name.name == name {
                    return Some((p.name.span.start, p.name.span.end));
                }
            }
            find_def_in_expr(body, name)
        }
        ExprKind::If(i) => {
            if let Some(s) = find_def_in_expr(&i.cond, name) {
                return Some(s);
            }
            if let Some(s) = find_def_in_block(&i.then, name) {
                return Some(s);
            }
            match &i.else_ {
                Some(ast::ElseBranch::Block(b)) => find_def_in_block(b, name),
                Some(ast::ElseBranch::If(inner)) => {
                    // Re-wrap as expr walk via nested if fields.
                    if let Some(s) = find_def_in_expr(&inner.cond, name) {
                        return Some(s);
                    }
                    if let Some(s) = find_def_in_block(&inner.then, name) {
                        return Some(s);
                    }
                    match &inner.else_ {
                        Some(ast::ElseBranch::Block(b)) => find_def_in_block(b, name),
                        Some(ast::ElseBranch::If(_)) => {
                            // Deeper chains: walk as nested structure.
                            find_def_in_expr(
                                &Expr {
                                    span: expr.span,
                                    kind: ExprKind::If(inner.as_ref().clone()),
                                },
                                name,
                            )
                        }
                        None => None,
                    }
                }
                None => None,
            }
        }
        ExprKind::Match {
            scrutinee, arms, ..
        } => {
            if let Some(s) = find_def_in_expr(scrutinee, name) {
                return Some(s);
            }
            for arm in arms {
                if let Some(s) = find_def_in_pattern(&arm.pattern, name) {
                    return Some(s);
                }
                if let Some(g) = &arm.guard {
                    if let Some(s) = find_def_in_expr(g, name) {
                        return Some(s);
                    }
                }
                if let Some(s) = find_def_in_expr(&arm.body, name) {
                    return Some(s);
                }
            }
            None
        }
        ExprKind::Call { callee, args } => {
            if let Some(s) = find_def_in_expr(callee, name) {
                return Some(s);
            }
            for a in args {
                match a {
                    ast::Arg::Labeled { value, .. }
                    | ast::Arg::Bare(value)
                    | ast::Arg::Spread(value) => {
                        if let Some(s) = find_def_in_expr(value, name) {
                            return Some(s);
                        }
                    }
                }
            }
            None
        }
        ExprKind::Binary { lhs, rhs, .. }
        | ExprKind::Pipe {
            subject: lhs,
            stage: rhs,
            ..
        } => find_def_in_expr(lhs, name).or_else(|| find_def_in_expr(rhs, name)),
        ExprKind::Ternary {
            cond,
            then_branch,
            else_branch,
        } => find_def_in_expr(cond, name)
            .or_else(|| find_def_in_expr(then_branch, name))
            .or_else(|| find_def_in_expr(else_branch, name)),
        ExprKind::Unary { operand, .. }
        | ExprKind::Propagate(operand)
        | ExprKind::Await(operand)
        | ExprKind::Return(operand)
        | ExprKind::Produce(operand)
        | ExprKind::Panic(operand)
        | ExprKind::Inspect(operand) => find_def_in_expr(operand, name),
        ExprKind::Field { base, .. } | ExprKind::OptField { base, .. } => {
            find_def_in_expr(base, name)
        }
        ExprKind::Index { base, index } => {
            find_def_in_expr(base, name).or_else(|| find_def_in_expr(index, name))
        }
        ExprKind::DictLit(entries) => {
            for e in entries {
                if let Some(s) =
                    find_def_in_expr(&e.key, name).or_else(|| find_def_in_expr(&e.value, name))
                {
                    return Some(s);
                }
            }
            None
        }
        ExprKind::Record(items) => {
            for item in items {
                match item {
                    ast::RecordItem::Field { value, .. } | ast::RecordItem::Spread(value) => {
                        if let Some(s) = find_def_in_expr(value, name) {
                            return Some(s);
                        }
                    }
                }
            }
            None
        }
        ExprKind::List(elems) => {
            for e in elems {
                if let Some(s) = find_def_in_expr(e, name) {
                    return Some(s);
                }
            }
            None
        }
        ExprKind::Template(t) => {
            for (hole, _) in &t.rest {
                if let Some(s) = find_def_in_expr(hole, name) {
                    return Some(s);
                }
            }
            None
        }
        _ => None,
    }
}

// ─────────────────────────── document symbols ───────────────────────────

pub fn document_symbols(doc: &Document) -> Vec<DocumentSymbol> {
    let Some(parsed) = try_parse(doc) else {
        return Vec::new();
    };
    let mut out = Vec::new();
    for decl in &parsed.module.decls {
        match decl {
            Decl::Function(f) => {
                out.push(DocumentSymbol {
                    name: f.name.name.clone(),
                    detail: f.return_type.as_ref().map(type_expr_display),
                    kind: SymbolKind::Function,
                    range: span_to_range(&doc.text, f.span.start, f.span.end),
                    selection_range: span_to_range(&doc.text, f.name.span.start, f.name.span.end),
                    children: Vec::new(),
                });
            }
            Decl::TypeAdt(t) => {
                let mut children = Vec::new();
                for ctor in &t.ctors {
                    children.push(DocumentSymbol {
                        name: ctor.name.name.clone(),
                        detail: None,
                        kind: SymbolKind::EnumMember,
                        range: span_to_range(&doc.text, ctor.span.start, ctor.span.end),
                        selection_range: span_to_range(
                            &doc.text,
                            ctor.name.span.start,
                            ctor.name.span.end,
                        ),
                        children: Vec::new(),
                    });
                }
                out.push(DocumentSymbol {
                    name: t.name.name.clone(),
                    detail: None,
                    kind: SymbolKind::Enum,
                    range: span_to_range(&doc.text, t.span.start, t.span.end),
                    selection_range: span_to_range(&doc.text, t.name.span.start, t.name.span.end),
                    children,
                });
            }
            Decl::TypeAbstract(t) => {
                out.push(DocumentSymbol {
                    name: t.name.name.clone(),
                    detail: Some(type_expr_display(&t.underlying)),
                    kind: SymbolKind::Struct,
                    range: span_to_range(&doc.text, t.span.start, t.span.end),
                    selection_range: span_to_range(&doc.text, t.name.span.start, t.name.span.end),
                    children: Vec::new(),
                });
            }
            Decl::TypeSubset(t) => {
                let parent = type_expr_display(&t.parent);
                let mut children = Vec::new();
                for c in &t.ctors {
                    children.push(DocumentSymbol {
                        name: c.name.clone(),
                        detail: Some(format!("of {parent}")),
                        kind: SymbolKind::EnumMember,
                        range: span_to_range(&doc.text, c.span.start, c.span.end),
                        selection_range: span_to_range(&doc.text, c.span.start, c.span.end),
                        children: Vec::new(),
                    });
                }
                out.push(DocumentSymbol {
                    name: t.name.name.clone(),
                    detail: Some(format!(
                        "{{ {} }} of {parent}",
                        t.ctors
                            .iter()
                            .map(|c| c.name.as_str())
                            .collect::<Vec<_>>()
                            .join(", ")
                    )),
                    kind: SymbolKind::Enum,
                    range: span_to_range(&doc.text, t.span.start, t.span.end),
                    selection_range: span_to_range(&doc.text, t.name.span.start, t.name.span.end),
                    children,
                });
            }
            Decl::Let(l) => {
                out.push(DocumentSymbol {
                    name: l.name.name.clone(),
                    detail: l.annotation.as_ref().map(type_expr_display),
                    kind: SymbolKind::Variable,
                    range: span_to_range(&doc.text, l.span.start, l.span.end),
                    selection_range: span_to_range(&doc.text, l.name.span.start, l.name.span.end),
                    children: Vec::new(),
                });
            }
            Decl::Test(t) => {
                out.push(DocumentSymbol {
                    name: format!("test \"{}\"", t.name.value),
                    detail: None,
                    kind: SymbolKind::Method,
                    range: span_to_range(&doc.text, t.span.start, t.span.end),
                    selection_range: span_to_range(&doc.text, t.name.span.start, t.name.span.end),
                    children: Vec::new(),
                });
            }
            Decl::Extern(e) => {
                for f in &e.fns {
                    let ono_name = f
                        .rename
                        .as_ref()
                        .map(|r| r.name.clone())
                        .unwrap_or_else(|| f.foreign_name.name.clone());
                    let sel = f
                        .rename
                        .as_ref()
                        .map(|r| (r.span.start, r.span.end))
                        .unwrap_or((f.foreign_name.span.start, f.foreign_name.span.end));
                    out.push(DocumentSymbol {
                        name: ono_name,
                        detail: Some(type_expr_display(&f.return_type)),
                        kind: SymbolKind::Function,
                        range: span_to_range(&doc.text, f.span.start, f.span.end),
                        selection_range: span_to_range(&doc.text, sel.0, sel.1),
                        children: Vec::new(),
                    });
                }
            }
        }
    }
    out
}

// ─────────────────────────── completion ───────────────────────────

const KEYWORDS: &[&str] = &[
    "let", "function", "type", "export", "import", "as", "if", "else", "match", "return",
    "produce", "async", "await", "try", "extern", "test", "panic", "inspect", "true",
    "false", "void", "private",
];

/// Single-document completion (no multi-file import resolution).
pub fn completion(doc: &Document, position: Position) -> Vec<CompletionItem> {
    completion_in_workspace(None, doc, position)
}

/// Completion with multi-file typecheck when a document store is available.
pub fn completion_in_workspace(
    store: Option<&DocumentStore>,
    doc: &Document,
    position: Position,
) -> Vec<CompletionItem> {
    let byte = position_to_byte(&doc.text, position).unwrap_or(0);

    // After `.` / `?.`: type-directed fields or module exports — never keywords.
    if let Some(ctx) = field_complete_ctx(&doc.text, byte) {
        return member_completions(store, doc, &ctx).unwrap_or_default();
    }

    let mut items: Vec<CompletionItem> = KEYWORDS
        .iter()
        .map(|k| CompletionItem {
            label: (*k).to_string(),
            kind: Some(CompletionItemKind::Keyword),
            detail: None,
            insert_text: None,
        })
        .collect();

    if let Some(parsed) = try_parse(doc) {
        let mut names: Vec<(String, CompletionItemKind, Option<String>)> = Vec::new();
        collect_module_completions(&parsed.module, &mut names);
        collect_scope_completions(&parsed.module, byte, &mut names);
        for (label, kind, detail) in names {
            if items.iter().any(|i| i.label == label) {
                continue;
            }
            items.push(CompletionItem {
                label,
                kind: Some(kind),
                detail,
                insert_text: None,
            });
        }
    }
    items
}

/// Cursor is in a field-access position: `base.|` or `base.par|`.
struct FieldCompleteCtx {
    /// Exclusive end of the base expression (byte just before `.` or `?.`).
    base_end: u32,
    /// Partial field name typed after the dot (may be empty).
    partial: String,
    /// Exclusive end of `.` / `?.` (start of partial).
    after_dot: u32,
}

fn field_complete_ctx(text: &str, byte: u32) -> Option<FieldCompleteCtx> {
    let b = text.as_bytes();
    let mut i = (byte as usize).min(b.len());
    // Walk back through a partial field identifier.
    while i > 0 {
        let c = b[i - 1];
        if c.is_ascii_alphanumeric() || c == b'_' {
            i -= 1;
        } else {
            break;
        }
    }
    let partial_start = i;
    let partial = text[partial_start..(byte as usize).min(text.len())].to_string();
    if i == 0 || b[i - 1] != b'.' {
        return None;
    }
    i -= 1; // consume `.`
    // Optional `?.`
    let base_end = if i > 0 && b[i - 1] == b'?' {
        (i - 1) as u32
    } else {
        i as u32
    };
    if base_end == 0 {
        return None;
    }
    Some(FieldCompleteCtx {
        base_end,
        partial,
        after_dot: partial_start as u32,
    })
}

fn looks_like_label_start(s: &str) -> bool {
    let mut chars = s.chars().peekable();
    let Some(first) = chars.next() else {
        return false;
    };
    if !(first.is_ascii_lowercase() || first == '_') {
        return false;
    }
    for c in chars {
        if c.is_ascii_alphanumeric() || c == '_' {
            continue;
        }
        return c == ':';
    }
    false
}

/// Make incomplete `base.|` / `base.par|` parseable for typecheck.
fn patch_field_completion(text: &str, ctx: &FieldCompleteCtx) -> String {
    let after_partial = (ctx.after_dot as usize).saturating_add(ctx.partial.len());
    let after_partial = after_partial.min(text.len());
    let mut out = String::with_capacity(text.len() + 16);
    out.push_str(&text[..ctx.after_dot as usize]);
    // Must be a legal lower-case identifier (leading `_` is the wildcard).
    out.push_str("onoComplete");
    let rest = &text[after_partial..];
    let trimmed = rest.trim_start();
    let ws_len = rest.len().saturating_sub(trimmed.len());
    if looks_like_label_start(trimmed) {
        out.push(',');
        out.push_str(&rest[..ws_len]);
        out.push_str(trimmed);
    } else {
        out.push_str(rest);
    }
    out
}

/// Shape/record fields or module exports after `.` / `?.`.
fn member_completions(
    store: Option<&DocumentStore>,
    doc: &Document,
    ctx: &FieldCompleteCtx,
) -> Option<Vec<CompletionItem>> {
    let patched = patch_field_completion(&doc.text, ctx);
    let path_str = path_from_uri(&doc.uri);
    let result = match store {
        Some(store) if !store.is_empty() => {
            let docs = store.documents();
            let mut inputs = Vec::with_capacity(docs.len());
            for (i, d) in docs.iter().enumerate() {
                let p = path_from_uri(&d.uri);
                let text = if d.uri == doc.uri {
                    patched.clone()
                } else {
                    d.text.clone()
                };
                inputs.push(CheckFileInput {
                    path: PathBuf::from(&p),
                    display_name: PathBuf::from(&p).into_os_string(),
                    text,
                    file_id: FileId(i as u32),
                });
            }
            check::check_files(inputs)
        }
        _ => check::check_source(&path_str, &patched),
    };

    let module_key = check::module_key_for(std::path::Path::new(&path_str));
    let type_info = result
        .type_info_for(&module_key)
        .or_else(|| result.type_info_for(&path_str))
        .unwrap_or_else(|| result.type_info());

    // Type of the base expression: tightest named entry ending at `base_end`,
    // else any entry covering the last byte of the base.
    let base_byte = ctx.base_end.saturating_sub(1);
    let entry = type_info
        .entries()
        .iter()
        .filter(|e| e.end == ctx.base_end && e.start < e.end)
        .min_by_key(|e| e.end.saturating_sub(e.start))
        .or_else(|| type_info.type_at(base_byte))?;

    let partial = ctx.partial.as_str();

    // `list.` / `dict.` / imported module binders.
    if let Some(mod_path) = entry.ty.module_marker_path() {
        let mut items: Vec<CompletionItem> = result
            .exports_for_module(mod_path)
            .iter()
            .filter(|e| partial.is_empty() || e.name.starts_with(partial))
            .map(|e| CompletionItem {
                label: e.name.clone(),
                kind: Some(if e.is_function {
                    CompletionItemKind::Function
                } else {
                    CompletionItemKind::EnumMember
                }),
                detail: Some(e.ty_display.clone()),
                insert_text: None,
            })
            .collect();
        items.sort_by(|a, b| a.label.cmp(&b.label));
        return if items.is_empty() { None } else { Some(items) };
    }

    let fields = result.fields_for(&entry.ty, &module_key);
    if fields.is_empty() {
        return None;
    }

    let mut items: Vec<CompletionItem> = fields
        .into_iter()
        .filter(|(name, _)| partial.is_empty() || name.starts_with(partial))
        .map(|(name, ty)| CompletionItem {
            label: name,
            kind: Some(CompletionItemKind::Field),
            detail: Some(ty),
            insert_text: None,
        })
        .collect();
    items.sort_by(|a, b| a.label.cmp(&b.label));
    if items.is_empty() { None } else { Some(items) }
}

fn collect_module_completions(
    module: &Module,
    out: &mut Vec<(String, CompletionItemKind, Option<String>)>,
) {
    for decl in &module.decls {
        match decl {
            Decl::Function(f) => out.push((
                f.name.name.clone(),
                CompletionItemKind::Function,
                f.return_type.as_ref().map(type_expr_display),
            )),
            Decl::TypeAdt(t) => {
                out.push((t.name.name.clone(), CompletionItemKind::Enum, None));
                for ctor in &t.ctors {
                    out.push((
                        ctor.name.name.clone(),
                        CompletionItemKind::EnumMember,
                        Some(format!("constructor of {}", t.name.name)),
                    ));
                }
            }
            Decl::TypeAbstract(t) => out.push((
                t.name.name.clone(),
                CompletionItemKind::Struct,
                Some(type_expr_display(&t.underlying)),
            )),
            Decl::TypeSubset(t) => out.push((
                t.name.name.clone(),
                CompletionItemKind::Enum,
                Some(format!(
                    "{{ {} }} of …",
                    t.ctors
                        .iter()
                        .map(|c| c.name.as_str())
                        .collect::<Vec<_>>()
                        .join(", ")
                )),
            )),
            Decl::Let(l) => out.push((
                l.name.name.clone(),
                CompletionItemKind::Variable,
                l.annotation.as_ref().map(type_expr_display),
            )),
            Decl::Extern(e) => {
                for f in &e.fns {
                    let name = f
                        .rename
                        .as_ref()
                        .map(|r| r.name.clone())
                        .unwrap_or_else(|| f.foreign_name.name.clone());
                    out.push((
                        name,
                        CompletionItemKind::Function,
                        Some(type_expr_display(&f.return_type)),
                    ));
                }
            }
            Decl::Test(_) => {}
        }
    }
    for imp in &module.imports {
        match &imp.kind {
            ast::ImportKind::Plain => {
                // Bind last path segment as module name when possible.
                let path = &imp.path.value;
                if let Some(seg) = path.rsplit('/').next() {
                    if !seg.is_empty() {
                        out.push((seg.to_string(), CompletionItemKind::Module, None));
                    }
                }
            }
            ast::ImportKind::Alias(a) => {
                out.push((a.name.clone(), CompletionItemKind::Module, None));
            }
            ast::ImportKind::Named(items) => {
                for item in items {
                    match item {
                        ast::ImportItem::Type(n) | ast::ImportItem::Ctor(n) => {
                            out.push((n.name.clone(), CompletionItemKind::Class, None));
                        }
                    }
                }
            }
        }
    }
}

fn collect_scope_completions(
    module: &Module,
    byte: u32,
    out: &mut Vec<(String, CompletionItemKind, Option<String>)>,
) {
    for decl in &module.decls {
        if let Decl::Function(f) = decl {
            if f.span.start <= byte && byte <= f.span.end {
                for p in &f.params {
                    out.push((
                        p.label.name.clone(),
                        CompletionItemKind::Variable,
                        Some(type_expr_display(&p.ty)),
                    ));
                }
                collect_block_lets(&f.body, byte, out);
            }
        }
    }
}

fn collect_block_lets(
    block: &Block,
    byte: u32,
    out: &mut Vec<(String, CompletionItemKind, Option<String>)>,
) {
    for item in &block.items {
        match item {
            BlockItem::Let(l) => {
                if l.span.end <= byte {
                    push_lhs_names(&l.lhs, out);
                }
                // Nested blocks inside the value.
                walk_expr_blocks(&l.value, byte, out);
            }
            BlockItem::Expr(e) => walk_expr_blocks(e, byte, out),
        }
    }
}

fn push_lhs_names(lhs: &LetLhs, out: &mut Vec<(String, CompletionItemKind, Option<String>)>) {
    match lhs {
        LetLhs::Name(n) => out.push((n.name.clone(), CompletionItemKind::Variable, None)),
        LetLhs::Record(r) => {
            for f in &r.fields {
                match f {
                    ast::RecordFieldPattern::Pun(n) => {
                        out.push((n.name.clone(), CompletionItemKind::Variable, None));
                    }
                    ast::RecordFieldPattern::Named { pattern, .. } => {
                        push_pattern_names(pattern, out);
                    }
                }
            }
        }
        LetLhs::Ctor(c) => {
            for a in &c.args {
                match a {
                    ast::CtorPatternArg::Named { pattern, .. }
                    | ast::CtorPatternArg::Bare(pattern) => push_pattern_names(pattern, out),
                }
            }
        }
    }
}

fn push_pattern_names(pat: &Pattern, out: &mut Vec<(String, CompletionItemKind, Option<String>)>) {
    match &pat.kind {
        PatternKind::Binding(n) => out.push((n.clone(), CompletionItemKind::Variable, None)),
        PatternKind::As { inner, name } => {
            out.push((name.name.clone(), CompletionItemKind::Variable, None));
            push_pattern_names(inner, out);
        }
        PatternKind::Ctor(c) => {
            for a in &c.args {
                match a {
                    ast::CtorPatternArg::Named { pattern, .. }
                    | ast::CtorPatternArg::Bare(pattern) => push_pattern_names(pattern, out),
                }
            }
        }
        PatternKind::Record(r) => {
            for f in &r.fields {
                match f {
                    ast::RecordFieldPattern::Pun(n) => {
                        out.push((n.name.clone(), CompletionItemKind::Variable, None));
                    }
                    ast::RecordFieldPattern::Named { pattern, .. } => {
                        push_pattern_names(pattern, out);
                    }
                }
            }
        }
        PatternKind::List(l) => {
            for e in &l.elements {
                push_pattern_names(e, out);
            }
            if let Some(ast::ListRest::Binding(n)) = &l.rest {
                out.push((n.name.clone(), CompletionItemKind::Variable, None));
            }
        }
        PatternKind::Or(alts) => {
            // Same names across alts; first alt is enough for completion.
            if let Some(first) = alts.first() {
                push_pattern_names(first, out);
            }
        }
        _ => {}
    }
}

fn walk_expr_blocks(
    expr: &Expr,
    byte: u32,
    out: &mut Vec<(String, CompletionItemKind, Option<String>)>,
) {
    match &expr.kind {
        ExprKind::Block(b) => collect_block_lets(b, byte, out),
        ExprKind::Lambda { params, body } => {
            if expr.span.start <= byte && byte <= expr.span.end {
                for p in params {
                    out.push((p.name.name.clone(), CompletionItemKind::Variable, None));
                }
            }
            walk_expr_blocks(body, byte, out);
        }
        ExprKind::If(i) => {
            walk_expr_blocks(&i.cond, byte, out);
            collect_block_lets(&i.then, byte, out);
            match &i.else_ {
                Some(ast::ElseBranch::Block(b)) => collect_block_lets(b, byte, out),
                Some(ast::ElseBranch::If(inner)) => {
                    walk_expr_blocks(&inner.cond, byte, out);
                    collect_block_lets(&inner.then, byte, out);
                    if let Some(ast::ElseBranch::Block(b)) = &inner.else_ {
                        collect_block_lets(b, byte, out);
                    }
                }
                None => {}
            }
        }
        ExprKind::Match {
            scrutinee, arms, ..
        } => {
            walk_expr_blocks(scrutinee, byte, out);
            for arm in arms {
                if arm.span.start <= byte && byte <= arm.span.end {
                    push_pattern_names(&arm.pattern, out);
                }
                if let Some(g) = &arm.guard {
                    walk_expr_blocks(g, byte, out);
                }
                walk_expr_blocks(&arm.body, byte, out);
            }
        }
        ExprKind::Call { callee, args } => {
            walk_expr_blocks(callee, byte, out);
            for a in args {
                match a {
                    ast::Arg::Labeled { value, .. }
                    | ast::Arg::Bare(value)
                    | ast::Arg::Spread(value) => walk_expr_blocks(value, byte, out),
                }
            }
        }
        ExprKind::Binary { lhs, rhs, .. }
        | ExprKind::Pipe {
            subject: lhs,
            stage: rhs,
            ..
        } => {
            walk_expr_blocks(lhs, byte, out);
            walk_expr_blocks(rhs, byte, out);
        }
        ExprKind::Ternary {
            cond,
            then_branch,
            else_branch,
        } => {
            walk_expr_blocks(cond, byte, out);
            walk_expr_blocks(then_branch, byte, out);
            walk_expr_blocks(else_branch, byte, out);
        }
        ExprKind::Unary { operand, .. }
        | ExprKind::Propagate(operand)
        | ExprKind::Await(operand)
        | ExprKind::Return(operand)
        | ExprKind::Produce(operand)
        | ExprKind::Panic(operand)
        | ExprKind::Inspect(operand)
        | ExprKind::Field { base: operand, .. }
        | ExprKind::OptField { base: operand, .. } => walk_expr_blocks(operand, byte, out),
        ExprKind::Index { base, index } => {
            walk_expr_blocks(base, byte, out);
            walk_expr_blocks(index, byte, out);
        }
        ExprKind::DictLit(entries) => {
            for e in entries {
                walk_expr_blocks(&e.key, byte, out);
                walk_expr_blocks(&e.value, byte, out);
            }
        }
        ExprKind::Record(items) => {
            for item in items {
                match item {
                    ast::RecordItem::Field { value, .. } | ast::RecordItem::Spread(value) => {
                        walk_expr_blocks(value, byte, out);
                    }
                }
            }
        }
        ExprKind::List(elems) => {
            for e in elems {
                walk_expr_blocks(e, byte, out);
            }
        }
        ExprKind::Template(t) => {
            for (hole, _) in &t.rest {
                walk_expr_blocks(hole, byte, out);
            }
        }
        _ => {}
    }
}

// ─────────────────────────── signature help ───────────────────────────

pub fn signature_help(doc: &Document, position: Position) -> Option<SignatureHelp> {
    signature_help_in_workspace(None, doc, position)
}

/// Signature help with multi-file typecheck (for `list.map(…)` etc.).
pub fn signature_help_in_workspace(
    store: Option<&DocumentStore>,
    doc: &Document,
    position: Position,
) -> Option<SignatureHelp> {
    let byte = position_to_byte(&doc.text, position)?;
    let (callee, active_param) = find_call_context(&doc.text, byte)?;

    // Prefer local function declaration (full labeled params).
    if let Some(parsed) = try_parse(doc) {
        if let Some(f) = parsed.module.decls.iter().find_map(|d| match d {
            Decl::Function(f) if f.name.name == callee.method => Some(f),
            _ => None,
        }) {
            // Only if not a module-qualified call (`list.map` is not the local `map`).
            if callee.module.is_none() {
                return Some(signature_from_function_decl(f, active_param));
            }
        }
    }

    // Type-directed: use type-at of the method (or bare) name.
    let path_str = path_from_uri(&doc.uri);
    let result = match store {
        Some(store) if !store.is_empty() => {
            let docs = store.documents();
            let mut inputs = Vec::with_capacity(docs.len());
            for (i, d) in docs.iter().enumerate() {
                let p = path_from_uri(&d.uri);
                inputs.push(CheckFileInput {
                    path: PathBuf::from(&p),
                    display_name: PathBuf::from(&p).into_os_string(),
                    text: d.text.clone(),
                    file_id: FileId(i as u32),
                });
            }
            check::check_files(inputs)
        }
        _ => check::check_source(&path_str, &doc.text),
    };
    let module_key = check::module_key_for(std::path::Path::new(&path_str));
    let type_info = result
        .type_info_for(&module_key)
        .or_else(|| result.type_info_for(&path_str))
        .unwrap_or_else(|| result.type_info());

    // Method name span ends at callee.method_end; look up type there.
    let method_byte = callee.method_end.saturating_sub(1);
    let entry = type_info
        .entries()
        .iter()
        .filter(|e| {
            e.name.as_deref() == Some(callee.method.as_str())
                && e.start <= method_byte
                && method_byte < e.end
        })
        .min_by_key(|e| e.end.saturating_sub(e.start))
        .or_else(|| type_info.type_at(method_byte))?;

    let ty_str = entry.display_pretty();
    let label = match &callee.module {
        Some(m) => format!("{}.{}: {}", m, callee.method, ty_str),
        None => format!("{}: {}", callee.method, ty_str),
    };
    // Prefer labeled protocol when the checker recorded one on the type entry.
    let parameters = signature_params_from_type_display(&ty_str);
    let active = if parameters.is_empty() {
        None
    } else {
        Some(active_param.min(parameters.len().saturating_sub(1) as u32))
    };
    Some(SignatureHelp {
        signatures: vec![SignatureInformation {
            label,
            documentation: None,
            parameters: Some(parameters),
        }],
        active_signature: Some(0),
        active_parameter: active,
    })
}

fn signature_from_function_decl(f: &FunctionDecl, active_param: u32) -> SignatureHelp {
    let mut label = format!("{}(", f.name.name);
    let mut parameters = Vec::new();
    for (i, p) in f.params.iter().enumerate() {
        if i > 0 {
            label.push_str(", ");
        }
        let pl = format!("{}: {}", p.label.name, type_expr_display(&p.ty));
        label.push_str(&pl);
        parameters.push(ParameterInformation { label: pl });
    }
    label.push(')');
    if let Some(ret) = &f.return_type {
        label.push_str(": ");
        label.push_str(&type_expr_display(ret));
    }
    let active = if parameters.is_empty() {
        None
    } else {
        Some(active_param.min(parameters.len().saturating_sub(1) as u32))
    };
    SignatureHelp {
        signatures: vec![SignatureInformation {
            label,
            documentation: None,
            parameters: Some(parameters),
        }],
        active_signature: Some(0),
        active_parameter: active,
    }
}

/// Best-effort param labels from a function type display string.
fn signature_params_from_type_display(ty: &str) -> Vec<ParameterInformation> {
    // `(A, B) => R` or similar — extract inside first `(…)` before `=>`.
    let Some(open) = ty.find('(') else {
        return Vec::new();
    };
    let Some(close) = ty[open + 1..].find(')') else {
        return Vec::new();
    };
    let inner = &ty[open + 1..open + 1 + close];
    if inner.trim().is_empty() {
        return Vec::new();
    }
    // Split on commas at depth 0 (rough).
    let mut params = Vec::new();
    let mut depth = 0i32;
    let mut start = 0usize;
    let bytes = inner.as_bytes();
    for (i, &c) in bytes.iter().enumerate() {
        match c {
            b'(' | b'[' | b'<' => depth += 1,
            b')' | b']' | b'>' => depth -= 1,
            b',' if depth == 0 => {
                let p = inner[start..i].trim();
                if !p.is_empty() {
                    params.push(ParameterInformation {
                        label: p.to_string(),
                    });
                }
                start = i + 1;
            }
            _ => {}
        }
    }
    let p = inner[start..].trim();
    if !p.is_empty() {
        params.push(ParameterInformation {
            label: p.to_string(),
        });
    }
    params
}

/// Callee of the innermost call covering the cursor.
struct CallCallee {
    /// Module binder when `mod.method(`, else `None`.
    module: Option<String>,
    method: String,
    /// Exclusive end byte of the method/function name.
    method_end: u32,
}

/// Find the innermost call `name(` / `mod.name(` whose paren range covers `byte`.
fn find_call_context(text: &str, byte: u32) -> Option<(CallCallee, u32)> {
    let b = byte as usize;
    if b > text.len() {
        return None;
    }
    // Scan left for an open paren at depth 0 that is preceded by an identifier.
    let bytes = text.as_bytes();
    let mut depth = 0i32;
    let mut i = b;
    while i > 0 {
        i -= 1;
        match bytes[i] {
            b')' | b']' | b'}' => depth += 1,
            b'(' => {
                if depth == 0 {
                    // Identifier immediately before '(' (skip whitespace).
                    let mut j = i;
                    while j > 0 && bytes[j - 1].is_ascii_whitespace() {
                        j -= 1;
                    }
                    if j == 0 {
                        return None;
                    }
                    let end = j;
                    let mut start = j;
                    while start > 0 && is_ident_byte(bytes[start - 1]) {
                        start -= 1;
                    }
                    if start == end {
                        return None;
                    }
                    let method = text[start..end].to_string();
                    let method_end = end as u32;
                    // Optional `module.` before the method.
                    let mut module = None;
                    let mut k = start;
                    while k > 0 && bytes[k - 1].is_ascii_whitespace() {
                        k -= 1;
                    }
                    if k > 0 && bytes[k - 1] == b'.' {
                        k -= 1;
                        while k > 0 && bytes[k - 1].is_ascii_whitespace() {
                            k -= 1;
                        }
                        let mod_end = k;
                        let mut mod_start = k;
                        while mod_start > 0 && is_ident_byte(bytes[mod_start - 1]) {
                            mod_start -= 1;
                        }
                        if mod_start < mod_end {
                            module = Some(text[mod_start..mod_end].to_string());
                        }
                    }
                    // Count top-level commas between '(' and cursor.
                    let active = count_active_param(&text[i + 1..b]);
                    return Some((
                        CallCallee {
                            module,
                            method,
                            method_end,
                        },
                        active,
                    ));
                }
                depth -= 1;
            }
            b'[' | b'{' => {
                depth -= 1;
                if depth < 0 {
                    return None;
                }
            }
            _ => {}
        }
    }
    None
}

fn count_active_param(inside: &str) -> u32 {
    let mut depth = 0i32;
    let mut commas = 0u32;
    let mut in_str = false;
    let mut chars = inside.chars().peekable();
    while let Some(c) = chars.next() {
        if in_str {
            if c == '\\' {
                let _ = chars.next();
            } else if c == '"' {
                in_str = false;
            }
            continue;
        }
        match c {
            '"' => in_str = true,
            '(' | '[' | '{' => depth += 1,
            ')' | ']' | '}' => depth -= 1,
            ',' if depth == 0 => commas += 1,
            _ => {}
        }
    }
    commas
}
