//! Mutable printer state, trivia/output primitives, and module traversal.

use super::{
    FormatError, GroupIndex, decl_end, decl_start, find_spelling_offset, is_whitespace_only_source,
    lex_tokens_for_carriers,
};
use crate::ast::Module;
use crate::diag::{SourceFile, Span};
use crate::lexer::Trivia;
use crate::lexer::TriviaKind;

mod syntax;

const INDENT: &str = "  ";

#[derive(Clone, Copy, PartialEq, Eq)]
enum EmitMode {
    /// Count bytes only (premeasure pass).
    Measure,
    /// Write into the reserved buffer.
    Emit,
}

#[derive(Clone, Copy)]
enum BetweenLayout {
    /// Trivia between `:` and its value (R-M3-5 colon forms).
    AfterColon,
    /// Trivia between an infix/postfix operator and its right operand.
    AfterOperator,
    /// Trivia before a keyword (`else`) or separated punctuation token.
    BeforeKeyword,
}

pub(super) struct Printer<'a> {
    file: &'a SourceFile,
    trivia: &'a [Trivia],
    trivia_i: usize,
    mode: EmitMode,
    /// Final reserved buffer in Emit mode; empty unused string in Measure.
    out: String,
    /// Measured byte length in Measure mode.
    measured: usize,
    /// Current indentation level (number of INDENT units).
    indent: usize,
    /// Column of the current physical line (Unicode scalars).
    col: usize,
    /// Provenance-verified tokens for raw-carrier emission (PLAN.md).
    tokens: Vec<crate::token::Token>,
    /// Indexed group peel/containment (near-linear on shallow siblings).
    /// Built from the parse's erased parenthesis groups (R-M3-9 retention).
    group_index: &'a GroupIndex,
    /// Parent-owned trailing scalars after this construct's closer that cannot
    /// start a new Keep-mode line (broken-list commas, etc.) (R-M3-6/8).
    parent_owned_suffix: usize,
}

impl<'a> Printer<'a> {
    pub(super) fn new_measure(
        file: &'a SourceFile,
        trivia: &'a [Trivia],
        group_index: &'a GroupIndex,
    ) -> Result<Self, FormatError> {
        Ok(Printer {
            file,
            trivia,
            trivia_i: 0,
            mode: EmitMode::Measure,
            out: String::new(),
            measured: 0,
            indent: 0,
            col: 0,
            tokens: lex_tokens_for_carriers(file.text())?,
            group_index,
            parent_owned_suffix: 0,
        })
    }

    /// Emit into a premeasured, successfully reserved final buffer (R-M3-13).
    pub(super) fn new_emit(
        file: &'a SourceFile,
        trivia: &'a [Trivia],
        group_index: &'a GroupIndex,
        buf: String,
    ) -> Result<Self, FormatError> {
        Ok(Printer {
            file,
            trivia,
            trivia_i: 0,
            mode: EmitMode::Emit,
            out: buf,
            measured: 0,
            indent: 0,
            col: 0,
            tokens: lex_tokens_for_carriers(file.text())?,
            group_index,
            parent_owned_suffix: 0,
        })
    }

    pub(super) fn measured_len(&self) -> Result<usize, FormatError> {
        let mut n = self.measured;
        if n == 0 {
            return Ok(0);
        }
        // Final LF terminator for nonempty output.
        if !self.out_ends_with_lf_measure() {
            n = n
                .checked_add(1)
                .ok_or_else(|| FormatError::new("formatter size arithmetic overflow"))?;
        }
        // Cap trailing triple-LF in measure (finish will pop).
        Ok(n)
    }

    fn out_ends_with_lf_measure(&self) -> bool {
        // In measure mode we track via col==0 after newline once content exists.
        self.col == 0 && self.measured > 0
    }

    pub(super) fn finish(mut self) -> Result<String, FormatError> {
        // R-M3-3: empty stays empty; nonempty gets final LF.
        if self.out.is_empty() {
            return Ok(self.out);
        }
        if !self.out.ends_with('\n') {
            self.push_str("\n")?;
        }
        while self.out.ends_with("\n\n\n") {
            self.out.pop();
        }
        if self.out.len() > u32::MAX as usize {
            return Err(FormatError::new(
                "formatted output exceeds the u32 source-size limit",
            ));
        }
        Ok(self.out)
    }

    pub(super) fn emit_module(&mut self, module: &Module) -> Result<(), FormatError> {
        // Whole-source blank-only / whitespace-only equivalence (R-M3-3/R-M3-9).
        if module.imports.is_empty() && module.decls.is_empty() {
            let text = self.file.text();
            if text.is_empty() {
                return Ok(());
            }
            let only_ws = is_whitespace_only_source(text);
            let only_blank_trivia = self.trivia.iter().all(|t| t.kind == TriviaKind::BlankLine);
            if only_ws || (only_blank_trivia && !self.trivia.is_empty()) {
                // Nonempty whitespace-only (spaces/tabs/BOM/LF/CRLF) → exactly one LF.
                self.push_str("\n")?;
                return Ok(());
            }
            if self.trivia.is_empty() {
                // Nonempty but no trivia and no syntax: still whitespace-only path
                // already handled; if we get here with non-ws content but empty
                // module, treat as free-floating nothing.
                if only_ws {
                    self.push_str("\n")?;
                }
                return Ok(());
            }
            // Free-floating comments/docs only.
            while self.trivia_i < self.trivia.len() {
                self.emit_one_trivia_own_line()?;
            }
            return Ok(());
        }

        let first_span = module
            .imports
            .first()
            .map(|i| i.span.start)
            .or_else(|| module.decls.first().map(decl_start));

        if let Some(start) = first_span {
            self.emit_trivia_before(start)?;
        }

        for (i, imp) in module.imports.iter().enumerate() {
            if i > 0 {
                self.ensure_newline()?;
            }
            self.emit_trivia_before(imp.span.start)?;
            self.emit_import(imp)?;
            self.emit_eol_after(imp.span.end)?;
            self.ensure_newline()?;
        }

        for (i, decl) in module.decls.iter().enumerate() {
            if i > 0 || !module.imports.is_empty() {
                self.ensure_newline()?;
            }
            let start = decl_start(decl);
            self.emit_trivia_before(start)?;
            self.emit_decl(decl)?;
            self.emit_eol_after(decl_end(decl))?;
            self.ensure_newline()?;
        }

        while self.trivia_i < self.trivia.len() {
            self.emit_one_trivia_own_line()?;
        }
        Ok(())
    }

    /// Advance past blank-line trivia that starts before `before` without
    /// emitting it. Used when collapsing multi-line bar-match source to a
    /// single-line bar form (R-MATCH-BARS); comments force braced rewrite.
    fn skip_blank_trivia_until(&mut self, before: u32) {
        while self.trivia_i < self.trivia.len() {
            let t = &self.trivia[self.trivia_i];
            if t.span.start >= before {
                break;
            }
            if t.kind == TriviaKind::BlankLine {
                self.trivia_i += 1;
            } else {
                break;
            }
        }
    }

    /// Drop all trivia that starts before `before` without emitting.
    /// Only for layout rewrites that already inhibit when comments are present
    /// (R-FMT-COND-ARM / R-MATCH-BARS); never use across comment-bearing spans.
    fn skip_all_trivia_until(&mut self, before: u32) {
        while self.trivia_i < self.trivia.len() {
            let t = &self.trivia[self.trivia_i];
            if t.span.start >= before {
                break;
            }
            self.trivia_i += 1;
        }
    }

    /// Emit every remaining trivia whose span ends at or before `before`.
    fn emit_trivia_before(&mut self, before: u32) -> Result<(), FormatError> {
        while self.trivia_i < self.trivia.len() {
            let t = &self.trivia[self.trivia_i];
            if t.span.end > before && t.span.start >= before {
                break;
            }
            if t.span.start >= before {
                break;
            }
            // Trivia that starts before `before` belongs here.
            match t.kind {
                TriviaKind::BlankLine => {
                    self.emit_blank()?;
                    self.trivia_i += 1;
                }
                TriviaKind::Comment | TriviaKind::DocComment => {
                    self.emit_one_trivia_own_line()?;
                }
            }
        }
        Ok(())
    }

    /// Emit trivia strictly between `from` and `to` (e.g. after `:` before value).
    fn emit_trivia_between(
        &mut self,
        from: u32,
        to: u32,
        layout: BetweenLayout,
    ) -> Result<(), FormatError> {
        while self.trivia_i < self.trivia.len() {
            let t = &self.trivia[self.trivia_i];
            if t.span.start >= to {
                break;
            }
            if t.span.start < from {
                // Should have been consumed earlier; emit rather than drop.
                match t.kind {
                    TriviaKind::BlankLine => {
                        self.emit_blank()?;
                        self.trivia_i += 1;
                    }
                    TriviaKind::Comment | TriviaKind::DocComment => {
                        self.emit_one_trivia_own_line()?;
                    }
                }
                continue;
            }
            match (t.kind, layout) {
                (TriviaKind::BlankLine, _) => {
                    self.emit_blank()?;
                    self.trivia_i += 1;
                }
                (
                    TriviaKind::Comment | TriviaKind::DocComment,
                    BetweenLayout::AfterColon | BetweenLayout::AfterOperator,
                ) => {
                    // One continuation-indent decision per boundary for an
                    // arbitrary comment sequence (R-M3-5). Leave col==0 after
                    // each comment so the next comment/RHS does not create an
                    // indent-only blank line.
                    let mut continuation_applied = false;
                    while self.trivia_i < self.trivia.len() {
                        let t = &self.trivia[self.trivia_i];
                        if t.span.start >= to || t.span.start < from {
                            break;
                        }
                        match t.kind {
                            TriviaKind::BlankLine => {
                                // Blank lines between colon/op and RHS are not
                                // structural indent; emit without extra levels.
                                if self.col > 0 {
                                    self.force_newline()?;
                                }
                                self.emit_blank()?;
                                self.trivia_i += 1;
                            }
                            TriviaKind::Comment | TriviaKind::DocComment => {
                                let same_line = !self.source_has_newline(from, t.span.start);
                                if same_line && !continuation_applied {
                                    // `name: // keep` / `a + // keep` then RHS
                                    // on a continuation line (R-M3-5).
                                    self.push_str(" ")?;
                                    self.emit_comment_raw(t)?;
                                    self.trivia_i += 1;
                                    self.force_newline()?;
                                    self.indent += 1;
                                    continuation_applied = true;
                                } else if same_line {
                                    if self.col == 0 {
                                        self.emit_indent()?;
                                    } else {
                                        self.push_str(" ")?;
                                    }
                                    self.emit_comment_raw(t)?;
                                    self.trivia_i += 1;
                                    self.force_newline()?;
                                } else {
                                    if !continuation_applied {
                                        if self.col > 0 {
                                            self.force_newline()?;
                                        }
                                        self.indent += 1;
                                        continuation_applied = true;
                                    } else if self.col > 0 {
                                        self.force_newline()?;
                                    }
                                    if self.col == 0 {
                                        self.emit_indent()?;
                                    }
                                    self.emit_comment_raw(t)?;
                                    self.trivia_i += 1;
                                    self.force_newline()?;
                                }
                            }
                        }
                    }
                    // RHS (or further emission) starts on the continuation line.
                    if continuation_applied && self.col == 0 {
                        self.emit_indent()?;
                    }
                    continue;
                }
                (TriviaKind::Comment | TriviaKind::DocComment, BetweenLayout::BeforeKeyword) => {
                    // Own-line or EOL before `else` / separated colon / group
                    // interior: keep the following token on the next side
                    // (R-M3-5/8/9). Own-line comments always terminate their
                    // physical line so the next construct cannot glue on.
                    let same_line = !self.source_has_newline(from, t.span.start);
                    if same_line && self.col > 0 {
                        self.push_str(" ")?;
                        self.emit_comment_raw(t)?;
                        self.trivia_i += 1;
                        // Separated token continues on the next line.
                        self.force_newline()?;
                    } else {
                        self.force_newline()?;
                        if self.indent > 0 {
                            self.emit_indent()?;
                        }
                        self.emit_comment_raw(t)?;
                        self.trivia_i += 1;
                        self.force_newline()?;
                    }
                }
            }
        }
        Ok(())
    }

    /// Broken-list trailing comma with side-aware trivia (R-M3-5 / R-M3-9).
    ///
    /// When the source places a **comment** on the comma's left
    /// (`value // c\n  ,`), retain `value < comment < comma`. Otherwise the
    /// optional trailing comma is the ListElementTerminator before following
    /// trivia (`value, // c`). Blank-only gaps do not flip the order.
    fn emit_trailing_comma_side_aware(&mut self, element_end: u32) -> Result<(), FormatError> {
        let comma_off = self.source_element_comma_after(element_end);
        let comment_left_of_comma = comma_off
            .map(|comma| self.has_comment_trivia_in(element_end, comma))
            .unwrap_or(false);
        if comment_left_of_comma {
            let emitted_eol = self.emit_eol_after(element_end)?;
            if let Some(comma) = comma_off {
                if self.has_trivia_in(element_end, comma) {
                    self.emit_trivia_between(element_end, comma, BetweenLayout::BeforeKeyword)?;
                }
            }
            if emitted_eol || self.col > 0 {
                // Comma must not land on an EOL-comment line.
                self.force_newline()?;
                self.emit_indent()?;
            }
            self.push_str(",")?;
        } else {
            // Terminator first, then following trivia (R-M3-9).
            self.push_str(",")?;
            self.emit_eol_after(element_end)?;
        }
        Ok(())
    }

    /// Source `,` that terminates this list element, if present before the next
    /// non-trivia token. Uses token provenance over the full owning region so
    /// long EOL comments cannot hide the comma (R-M3-5). Newline tokens are
    /// skipped — they are Keep/Skip mode signals, not list terminators.
    fn source_element_comma_after(&self, element_end: u32) -> Option<u32> {
        let start_i = self.tokens.partition_point(|t| t.span.start < element_end);
        for t in &self.tokens[start_i..] {
            if matches!(t.kind, crate::token::TokenKind::Newline) {
                continue;
            }
            if !self.gap_only_ws_or_comments(element_end, t.span.start) {
                return None;
            }
            if matches!(t.kind, crate::token::TokenKind::Comma) {
                return Some(t.span.start);
            }
            // Next non-trivia, non-newline token is not a comma.
            return None;
        }
        None
    }

    fn gap_only_ws_or_comments(&self, from: u32, to: u32) -> bool {
        let text = self.file.text();
        let a = (from as usize).min(text.len());
        let b = (to as usize).min(text.len());
        if a > b {
            return false;
        }
        let mut i = a;
        while i < b {
            let c = text[i..].chars().next().unwrap();
            if matches!(c, ' ' | '\t' | '\n' | '\r') {
                i += c.len_utf8();
                continue;
            }
            if text[i..].starts_with("//") {
                // Skip to end of line or `to`.
                while i < b && text.as_bytes()[i] != b'\n' {
                    i += 1;
                }
                continue;
            }
            return false;
        }
        true
    }

    fn has_comment_trivia_in(&self, from: u32, to: u32) -> bool {
        let start = self.trivia.partition_point(|t| t.span.end <= from);
        for t in &self.trivia[start..] {
            if t.span.start >= to {
                break;
            }
            if t.span.start >= from
                && matches!(t.kind, TriviaKind::Comment | TriviaKind::DocComment)
            {
                return true;
            }
        }
        false
    }

    /// Returns whether an EOL comment was emitted after `after`.
    fn emit_eol_after(&mut self, after: u32) -> Result<bool, FormatError> {
        let mut emitted_eol_comment = false;
        while self.trivia_i < self.trivia.len() {
            let t = &self.trivia[self.trivia_i];
            if t.span.start < after {
                // Interior trivia not consumed by nested emitters — preserve
                // rather than drop (R-M3-5).
                match t.kind {
                    TriviaKind::BlankLine => {
                        self.emit_blank()?;
                        self.trivia_i += 1;
                    }
                    TriviaKind::Comment | TriviaKind::DocComment => {
                        self.emit_one_trivia_own_line()?;
                    }
                }
                continue;
            }
            // True EOL after an element/construct: only horizontal whitespace
            // and at most one optional trailing comma may intervene (R-M3-5
            // terminator transparency). Operators like `|>` must not be
            // skipped, so a line-end comment after a full pipeline is not
            // claimed by the pipeline head. Unattached end-of-line doc
            // comments (`///`) are also EOL trivia (R-M2-23 / R-M3-5) — if
            // moved to their own line they reattach to the next declaration.
            if matches!(t.kind, TriviaKind::Comment | TriviaKind::DocComment)
                && self.only_eol_gap_between(after, t.span.start)
            {
                self.push_str(" ")?;
                self.emit_comment_raw(t)?;
                self.trivia_i += 1;
                emitted_eol_comment = true;
                continue;
            }
            break;
        }
        Ok(emitted_eol_comment)
    }

    /// Infix operator with side-aware boundary trivia (R-M3-5).
    fn emit_infix_op_with_trivia(
        &mut self,
        left_end: u32,
        right_start: u32,
        op: &str,
    ) -> Result<(), FormatError> {
        let text = self.file.text();
        let op_off = find_spelling_offset(text, left_end, right_start, op);
        let (before_from, before_to, after_from, after_to) = if let Some(off) = op_off {
            let op_end = off + op.len() as u32;
            (left_end, off, op_end, right_start)
        } else {
            // Fallback: treat the whole gap as after-operator.
            (left_end, left_end, left_end, right_start)
        };

        let has_before = self.has_trivia_in(before_from, before_to);
        let has_after = self.has_trivia_in(after_from, after_to);

        if has_before {
            self.emit_trivia_between(before_from, before_to, BetweenLayout::BeforeKeyword)?;
            self.force_newline()?;
            self.indent += 1;
            self.emit_indent()?;
            self.push_str(op)?;
            self.indent = self.indent.saturating_sub(1);
        } else {
            self.push_str(" ")?;
            self.push_str(op)?;
        }

        if has_after {
            let indent_before = self.indent;
            self.emit_trivia_between(after_from, after_to, BetweenLayout::AfterOperator)?;
            // AfterOperator may have bumped indent for the right operand line.
            // Leave indent elevated for the caller to emit the right operand,
            // then restore — actually AfterColon style leaves indent high for
            // the value. Restore after the right operand is the caller's job
            // only if we document it. Mirror colon: restore here after value
            // by returning; callers emit rhs immediately, so keep elevated
            // indent and restore after... colon restores after value in
            // emit_arg_body. Here the rhs is emitted by the caller next.
            // Track with a side channel? Simpler: do not permanently bump —
            // AfterOperator layout already indented the next line; caller
            // emits rhs on that line. Restore indent after a marker.
            // Use the same pattern as colon: caller restores.
            // Store nothing — AfterOperator increases indent; we restore
            // after rhs by wrapping here... but rhs is outside. Restore
            // indent_before after the gap emission only when the rhs is
            // still to come on the already-indented line.
            let _ = indent_before;
            // Leave indent as AfterOperator set it (continuation for rhs).
            // Caller must not assume indent unchanged — binary emit restores.
        } else {
            self.push_str(" ")?;
        }
        Ok(())
    }

    /// Postfix operator (`.`, `?.`, `?`) with side-aware boundary trivia.
    /// Trivia on the right retains the operator on its left (R-M3-5).
    fn emit_postfix_op_with_trivia(
        &mut self,
        left_end: u32,
        right_start: u32,
        op: &str,
    ) -> Result<(), FormatError> {
        let text = self.file.text();
        // Tight propagate can pass equal left/right edges; search a short
        // window past the operand. Bounds are clamped to UTF-8 char boundaries
        // inside find_spelling_offset so multibyte scalars cannot panic (R-M3-13).
        let primary_to = right_start.max(left_end.saturating_add(op.len() as u32));
        let fallback_to = left_end
            .saturating_add(op.len().max(8) as u32)
            .min(text.len() as u32);
        let op_off = find_spelling_offset(text, left_end, primary_to, op)
            .or_else(|| find_spelling_offset(text, left_end, fallback_to, op));
        let before_to = op_off.unwrap_or(right_start);
        let after_from = op_off.map(|o| o + op.len() as u32).unwrap_or(left_end);
        let has_before = self.has_trivia_in(left_end, before_to);
        let has_after = self.has_trivia_in(after_from, right_start);
        if has_before {
            self.emit_trivia_between(left_end, before_to, BetweenLayout::BeforeKeyword)?;
            // Continuation line for the postfix token (R-M3-5 / §2.4).
            self.force_newline()?;
            self.indent += 1;
            self.emit_indent()?;
            self.push_str(op)?;
            // Always restore after the operator line. Right-side AfterOperator
            // applies exactly one continuation for the field name / operand;
            // retaining this bump double-indents when both sides have trivia
            // (R-M3-5: one continuation beyond the containing element).
            self.indent = self.indent.saturating_sub(1);
        } else {
            self.push_str(op)?;
        }
        if has_after {
            // Operator already emitted; place right-side trivia after it and
            // leave continuation indent for the field name / operand (R-M3-5).
            self.emit_trivia_between(after_from, right_start, BetweenLayout::AfterOperator)?;
        }
        Ok(())
    }

    /// Own-line trivia before a continuation operator (pipeline stages).
    fn emit_trivia_before_operator(&mut self, from: u32, to: u32) -> Result<(), FormatError> {
        while self.trivia_i < self.trivia.len() {
            let t = &self.trivia[self.trivia_i];
            if t.span.start >= to || t.span.start < from {
                break;
            }
            // Skip trivia that is purely after an operator token mid-gap;
            // those are handled by emit_after_operator_trivia. Here we only
            // want own-line comments that sit before the operator.
            match t.kind {
                TriviaKind::BlankLine => {
                    self.emit_blank()?;
                    self.trivia_i += 1;
                }
                TriviaKind::Comment | TriviaKind::DocComment => {
                    // If this comment is EOL after `from` (head end), it was
                    // already claimed by emit_eol_after. Own-line otherwise.
                    if self.only_eol_gap_between(from, t.span.start) {
                        break;
                    }
                    self.emit_one_trivia_own_line()?;
                }
            }
        }
        Ok(())
    }

    fn source_has_newline(&self, from: u32, to: u32) -> bool {
        let text = self.file.text();
        let a = (from as usize).min(text.len());
        let b = (to as usize).min(text.len());
        if a >= b {
            return false;
        }
        text[a..b].contains('\n')
    }

    /// Horizontal whitespace and at most one `,` — nothing else.
    fn only_eol_gap_between(&self, from: u32, to: u32) -> bool {
        let text = self.file.text();
        let a = (from as usize).min(text.len());
        let b = (to as usize).min(text.len());
        if a > b {
            return false;
        }
        let mut seen_comma = false;
        for c in text[a..b].chars() {
            match c {
                ' ' | '\t' => {}
                ',' if !seen_comma => seen_comma = true,
                _ => return false,
            }
        }
        true
    }

    fn emit_blank(&mut self) -> Result<(), FormatError> {
        self.ensure_newline_no_indent()?;
        // Cap at one blank occurrence → at most two consecutive LFs.
        if self.mode == EmitMode::Emit {
            if !self.out.ends_with("\n\n") {
                self.push_raw_lf()?;
            }
        } else {
            // Measure: count one extra LF if not already blank.
            self.push_raw_lf()?;
        }
        Ok(())
    }

    fn emit_comment_raw(&mut self, t: &Trivia) -> Result<(), FormatError> {
        let raw = self.slice(t.span)?.to_string();
        self.push_str(&raw)
    }

    fn emit_one_trivia_own_line(&mut self) -> Result<(), FormatError> {
        let t = &self.trivia[self.trivia_i];
        match t.kind {
            TriviaKind::BlankLine => {
                self.emit_blank()?;
                self.trivia_i += 1;
            }
            TriviaKind::Comment | TriviaKind::DocComment => {
                // If we are already on a correctly indented empty line, emit
                // the comment there; otherwise ensure newline + indent.
                if self.col == 0 {
                    if self.indent > 0
                        && (self.mode == EmitMode::Measure
                            || !self.out.is_empty()
                            || self.measured > 0)
                    {
                        self.emit_indent()?;
                    }
                } else if self.line_is_only_indent() {
                    // stay
                } else {
                    self.force_newline()?;
                    if self.indent > 0 {
                        self.emit_indent()?;
                    }
                }
                let raw = self.slice(t.span)?.to_string();
                self.push_str(&raw)?;
                self.force_newline()?;
                self.trivia_i += 1;
            }
        }
        Ok(())
    }

    fn push_raw_lf(&mut self) -> Result<(), FormatError> {
        self.push_str("\n")
    }

    fn force_newline(&mut self) -> Result<(), FormatError> {
        if self.mode == EmitMode::Emit {
            // Never invent a leading newline on an empty buffer.
            if !self.out.is_empty() && !self.out.ends_with('\n') {
                self.push_raw_char('\n')?;
            }
        } else if self.measured > 0 && self.col != 0 {
            self.measured = self
                .measured
                .checked_add(1)
                .ok_or_else(|| FormatError::new("formatter size arithmetic overflow"))?;
        }
        self.col = 0;
        Ok(())
    }

    fn ensure_newline_no_indent(&mut self) -> Result<(), FormatError> {
        self.force_newline()
    }

    fn line_is_only_indent(&self) -> bool {
        if self.mode != EmitMode::Emit {
            return self.col == self.indent * INDENT.len();
        }
        if let Some(pos) = self.out.rfind('\n') {
            let line = &self.out[pos + 1..];
            line.chars().all(|c| c == ' ') && line.len() == self.indent * INDENT.len()
        } else {
            self.out.chars().all(|c| c == ' ') && self.out.len() == self.indent * INDENT.len()
        }
    }

    /// Ordered range query over source-ordered trivia (PLAN.md source-order).
    /// Inspects only the slice whose starts fall in `[start, end)`.
    fn has_trivia_in(&self, start: u32, end: u32) -> bool {
        self.trivia_range_first(start, end).is_some()
    }

    /// Index of the first trivia with `span.start` in `[start, end)`, if any.
    fn trivia_range_first(&self, start: u32, end: u32) -> Option<usize> {
        if start >= end || self.trivia.is_empty() {
            return None;
        }
        let i = self.trivia.partition_point(|t| t.span.start < start);
        #[cfg(test)]
        {
            // Count binary-search steps + at most one entry inspect (linear-ish).
            super::TRIVIA_RANGE_INSPECTS.with(|c| {
                c.set(
                    c.get()
                        .saturating_add((self.trivia.len().ilog2() as u64).saturating_add(2)),
                );
            });
        }
        if i < self.trivia.len() && self.trivia[i].span.start < end {
            Some(i)
        } else {
            None
        }
    }

    fn slice(&self, span: Span) -> Result<&str, FormatError> {
        let text = self.file.text();
        let start = span.start as usize;
        let end = span.end as usize;
        if end > text.len() || start > end {
            return Err(FormatError::new(format!(
                "span {}..{} out of bounds for source length {}",
                start,
                end,
                text.len()
            )));
        }
        if !text.is_char_boundary(start) || !text.is_char_boundary(end) {
            return Err(FormatError::new(format!(
                "span {}..{} is not on UTF-8 boundaries",
                start, end
            )));
        }
        Ok(&text[start..end])
    }

    fn push_str(&mut self, s: &str) -> Result<(), FormatError> {
        for ch in s.chars() {
            self.push_raw_char(ch)?;
        }
        Ok(())
    }

    /// Write one scalar into the pre-reserved buffer (Emit) or counter (Measure).
    fn push_raw_char(&mut self, ch: char) -> Result<(), FormatError> {
        let ch_len = ch.len_utf8();
        if self.mode == EmitMode::Measure {
            self.measured = self
                .measured
                .checked_add(ch_len)
                .ok_or_else(|| FormatError::new("formatter size arithmetic overflow"))?;
            if self.measured > u32::MAX as usize {
                return Err(FormatError::new(
                    "formatted output exceeds the u32 source-size limit",
                ));
            }
        } else {
            // Emit into the fallibly reserved final buffer only — never allocate
            // a second proportional String (R-M3-13).
            if self.out.len().saturating_add(ch_len) > self.out.capacity() {
                return Err(FormatError::new(
                    "formatter emission exceeded reserved capacity",
                ));
            }
            self.out.push(ch);
        }
        if ch == '\n' {
            self.col = 0;
        } else {
            self.col += 1;
        }
        Ok(())
    }

    fn ensure_newline(&mut self) -> Result<(), FormatError> {
        if self.mode == EmitMode::Emit {
            // Empty buffer is already "at line start" — do not invent a
            // leading LF (would re-anchor file-leading comments).
            if !self.out.is_empty() && !self.out.ends_with('\n') {
                self.push_raw_char('\n')?;
            }
        } else if self.measured > 0 && self.col != 0 {
            self.measured = self
                .measured
                .checked_add(1)
                .ok_or_else(|| FormatError::new("formatter size arithmetic overflow"))?;
            self.col = 0;
        }
        if self.col == 0
            && self.indent > 0
            && (self.mode == EmitMode::Measure || !self.out.is_empty() || self.measured > 0)
        {
            self.emit_indent()?;
        }
        Ok(())
    }

    fn emit_indent(&mut self) -> Result<(), FormatError> {
        for _ in 0..self.indent {
            self.push_str(INDENT)?;
        }
        Ok(())
    }
}
