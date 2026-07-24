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
    byte_to_position, position_to_byte, span_to_range, CompletionItem, CompletionItemKind,
    Diagnostic, DiagnosticSeverity, DocumentSymbol, Hover, Location, MarkupContent,
    ParameterInformation, Position, Range, SignatureHelp, SignatureInformation, SymbolKind,
    TextEdit,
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
        self.docs.insert(
            uri.clone(),
            Document {
                uri,
                version,
                text,
            },
        );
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
pub fn publishable_diagnostics_workspace(store: &DocumentStore) -> Vec<(String, i32, Vec<Diagnostic>)> {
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
        file_id_to_uri.insert(
            i as u32,
            (doc.uri.clone(), doc.version, doc.text.clone()),
        );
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
    ("import", "Import another module or named types/constructors."),
    ("as", "Rename an import or bind a pattern alias."),
    ("if", "Conditional expression."),
    ("else", "Alternate branch of `if`."),
    ("match", "Pattern match expression."),
    ("return", "Early return from the enclosing function (`Never`)."),
    (
        "produce",
        "Yield a value from an expression block (`{ … }`), including braced match arms and `if`/`else` arms (`Never` locally).",
    ),
    ("async", "Mark a function or test as asynchronous (`Task`)."),
    ("await", "Await a `Task`, yielding `Result`."),
    ("try", "Unwrap a `Result`, or early-return `Err` (R-TRY)."),
    ("extern", "Declare foreign function bindings."),
    ("test", "Declare a test block (type-checked, not run by `ono`)."),
    ("panic", "Abort with a message (`Never`)."),
    ("assert", "Assert a condition or panic."),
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
    if let Some(value) = hover_type_at(
        store,
        doc,
        byte,
        &ident.name,
        ident.start,
        ident.end,
    ) {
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

    let ty_str = entry.ty.to_string();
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
    } else if let Some(rest) = import_path.strip_prefix("std/") {
        format!("ono:{rest}")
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
            Decl::Let(l) if l.name.name == name => {
                let ann = l
                    .annotation
                    .as_ref()
                    .map(|t| format!(": {}", type_expr_display(t)))
                    .unwrap_or_default();
                return Some(format!("```ono\nlet {}{}\n```", l.name.name, ann));
            }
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
            let parts: Vec<String> = fields
                .iter()
                .map(|f| format!("{}: {}", f.name.name, type_expr_display(&f.ty)))
                .collect();
            format!("{{ {} }}", parts.join(", "))
        }
        TypeExprKind::Function { params, ret } => {
            let ps: Vec<String> = params.iter().map(type_expr_display).collect();
            format!("({}) => {}", ps.join(", "), type_expr_display(ret))
        }
    }
}

// ─────────────────────────── definition ───────────────────────────

pub fn definition(doc: &Document, position: Position) -> Option<Location> {
    let byte = position_to_byte(&doc.text, position)?;
    let ident = ident_at(&doc.text, byte)?;
    let parsed = try_parse(doc)?;
    let span = find_def_span(&parsed.module, &ident.name)?;
    Some(Location {
        uri: doc.uri.clone(),
        range: span_to_range(&doc.text, span.0, span.1),
    })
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
                    ast::ListRest::Binding(n) if n.name == name => {
                        Some((n.span.start, n.span.end))
                    }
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
        ExprKind::Match { scrutinee, arms, .. } => {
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
        | ExprKind::Assert(operand)
        | ExprKind::Inspect(operand) => find_def_in_expr(operand, name),
        ExprKind::Field { base, .. } | ExprKind::OptField { base, .. } => {
            find_def_in_expr(base, name)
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
                    selection_range: span_to_range(
                        &doc.text,
                        f.name.span.start,
                        f.name.span.end,
                    ),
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
                    selection_range: span_to_range(
                        &doc.text,
                        t.name.span.start,
                        t.name.span.end,
                    ),
                    children,
                });
            }
            Decl::TypeAbstract(t) => {
                out.push(DocumentSymbol {
                    name: t.name.name.clone(),
                    detail: Some(type_expr_display(&t.underlying)),
                    kind: SymbolKind::Struct,
                    range: span_to_range(&doc.text, t.span.start, t.span.end),
                    selection_range: span_to_range(
                        &doc.text,
                        t.name.span.start,
                        t.name.span.end,
                    ),
                    children: Vec::new(),
                });
            }
            Decl::Let(l) => {
                out.push(DocumentSymbol {
                    name: l.name.name.clone(),
                    detail: l.annotation.as_ref().map(type_expr_display),
                    kind: SymbolKind::Variable,
                    range: span_to_range(&doc.text, l.span.start, l.span.end),
                    selection_range: span_to_range(
                        &doc.text,
                        l.name.span.start,
                        l.name.span.end,
                    ),
                    children: Vec::new(),
                });
            }
            Decl::Test(t) => {
                out.push(DocumentSymbol {
                    name: format!("test \"{}\"", t.name.value),
                    detail: None,
                    kind: SymbolKind::Method,
                    range: span_to_range(&doc.text, t.span.start, t.span.end),
                    selection_range: span_to_range(
                        &doc.text,
                        t.name.span.start,
                        t.name.span.end,
                    ),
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
    "produce", "async", "await", "try", "extern", "test", "panic", "assert", "inspect", "true",
    "false", "void",
];

pub fn completion(doc: &Document, position: Position) -> Vec<CompletionItem> {
    let mut items: Vec<CompletionItem> = KEYWORDS
        .iter()
        .map(|k| CompletionItem {
            label: (*k).to_string(),
            kind: Some(CompletionItemKind::Keyword),
            detail: None,
            insert_text: None,
        })
        .collect();

    let byte = position_to_byte(&doc.text, position).unwrap_or(0);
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

fn push_lhs_names(
    lhs: &LetLhs,
    out: &mut Vec<(String, CompletionItemKind, Option<String>)>,
) {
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

fn push_pattern_names(
    pat: &Pattern,
    out: &mut Vec<(String, CompletionItemKind, Option<String>)>,
) {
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
        ExprKind::Match { scrutinee, arms, .. } => {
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
        | ExprKind::Assert(operand)
        | ExprKind::Inspect(operand)
        | ExprKind::Field { base: operand, .. }
        | ExprKind::OptField { base: operand, .. } => walk_expr_blocks(operand, byte, out),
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
    let byte = position_to_byte(&doc.text, position)?;
    let parsed = try_parse(doc)?;
    let (fn_name, active_param) = find_call_context(&doc.text, byte)?;
    let f = parsed.module.decls.iter().find_map(|d| match d {
        Decl::Function(f) if f.name.name == fn_name => Some(f),
        _ => None,
    })?;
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

/// Find the innermost call `name(` whose paren range covers `byte`.
/// Returns (function name, active parameter index by comma count).
fn find_call_context(text: &str, byte: u32) -> Option<(String, u32)> {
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
                    let name = text[start..end].to_string();
                    // Count top-level commas between '(' and cursor.
                    let active = count_active_param(&text[i + 1..b]);
                    return Some((name, active));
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
