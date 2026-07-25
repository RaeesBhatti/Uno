//! Code actions (`textDocument/codeAction`).
//!
//! Conservative: only emit a workspace edit when a diagnostic hint is a clear
//! single-identifier or single-token replacement for the diagnostic span.

use super::super::protocol::{CodeAction, Diagnostic, Position, Range, TextEdit, WorkspaceEdit};
use super::Document;

/// Compute code actions for diagnostics overlapping `range`.
///
/// Always succeeds (returns empty list when nothing applies) — never errors.
pub fn code_actions(
    doc: &Document,
    range: Range,
    context_diagnostics: &[Diagnostic],
) -> Vec<CodeAction> {
    let mut actions = Vec::new();
    for d in context_diagnostics {
        if !ranges_overlap(range, d.range) {
            continue;
        }
        if let Some(action) = action_from_diagnostic(doc, d) {
            actions.push(action);
        }
    }
    // Also re-check live workspace diagnostics if client sent none.
    if context_diagnostics.is_empty() {
        // Fall back to single-file check so the request never depends on client.
        let live = super::publishable_diagnostics(doc);
        for d in &live {
            if !ranges_overlap(range, d.range) {
                continue;
            }
            if let Some(action) = action_from_diagnostic(doc, d) {
                actions.push(action);
            }
        }
    }
    actions
}

fn action_from_diagnostic(doc: &Document, d: &Diagnostic) -> Option<CodeAction> {
    let hint = d
        .data
        .as_ref()
        .and_then(|v| v.get("hint"))
        .and_then(|h| h.as_str())
        .map(|s| s.to_string())
        .or_else(|| extract_help_hint(&d.message))?;

    let replacement = clear_replacement(&hint)?;
    // Only apply when the diagnostic range is a single-line identifier-ish span.
    if d.range.start.line != d.range.end.line {
        return None;
    }
    let span_text = text_in_range(&doc.text, d.range)?;
    // Safety: don't replace multi-token spans or empty spans.
    if span_text.is_empty() || span_text.contains(char::is_whitespace) {
        return None;
    }
    // Don't offer a no-op.
    if span_text == replacement {
        return None;
    }

    let title = format!("Replace with `{replacement}` ({})", d.code);
    let mut changes = std::collections::BTreeMap::new();
    changes.insert(
        doc.uri.clone(),
        vec![TextEdit {
            range: d.range,
            new_text: replacement,
        }],
    );
    Some(CodeAction {
        title,
        kind: Some("quickfix".into()),
        diagnostics: Some(vec![d.clone()]),
        edit: Some(WorkspaceEdit { changes }),
        is_preferred: Some(true),
    })
}

fn extract_help_hint(message: &str) -> Option<String> {
    // publishable_diagnostics appends "\nhelp: {hint}".
    let idx = message.find("\nhelp: ")?;
    Some(message[idx + "\nhelp: ".len()..].to_string())
}

/// Accept only hints that are clearly a single replacement token/identifier.
fn clear_replacement(hint: &str) -> Option<String> {
    let hint = hint.trim();
    // Patterns we accept:
    // 1. Bare identifier / keyword (e.g. "Int", "String")
    // 2. Backtick-wrapped single token: `foo` or `inspect(value)` — only if no spaces
    // 3. "use X" / "replace with X" short forms
    if let Some(inner) = extract_backtick_token(hint) {
        if is_simple_token(&inner) {
            return Some(inner);
        }
    }
    // "type Foo = Int   (§3.4 abstract type)" — too free-form; skip.
    // Only accept a pure identifier line.
    if is_simple_token(hint) {
        return Some(hint.to_string());
    }
    // "use a qualified call if you meant behavior: `value |> module.fn(…)`" — skip.
    None
}

fn extract_backtick_token(s: &str) -> Option<String> {
    let start = s.find('`')?;
    let rest = &s[start + 1..];
    let end = rest.find('`')?;
    let inner = &rest[..end];
    if inner.is_empty() {
        return None;
    }
    // Only one pair and nothing essential after for multi-token free text.
    Some(inner.to_string())
}

fn is_simple_token(s: &str) -> bool {
    if s.is_empty() || s.len() > 64 {
        return false;
    }
    // Allow identifiers, dotted paths, and simple call forms without spaces.
    if s.contains(char::is_whitespace) || s.contains('…') || s.contains('—') {
        return false;
    }
    s.chars().all(|c| {
        c.is_ascii_alphanumeric()
            || matches!(
                c,
                '_' | '.' | '(' | ')' | ':' | '<' | '>' | ',' | '|' | '?' | '!'
            )
    })
}

fn ranges_overlap(a: Range, b: Range) -> bool {
    // Inclusive start, exclusive-ish end via position ordering.
    pos_le(a.start, b.end) && pos_le(b.start, a.end)
}

fn pos_le(a: Position, b: Position) -> bool {
    a.line < b.line || (a.line == b.line && a.character <= b.character)
}

fn text_in_range(text: &str, range: Range) -> Option<String> {
    use super::super::protocol::position_to_byte;
    let start = position_to_byte(text, range.start)? as usize;
    let end = position_to_byte(text, range.end)? as usize;
    if start > end || end > text.len() {
        return None;
    }
    Some(text[start..end].to_string())
}
