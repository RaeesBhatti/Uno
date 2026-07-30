//! Syntax-directed canonical formatter (`ono fmt`, §6.4 / R-M3-*).
//!
//! Consumes a clean [`ParseOutput`] plus its origin-matched [`SourceFile`],
//! prints one non-configurable style, validates by re-lex/reparse, and
//! preserves raw carriers, written vector order, and anchored trivia.

use std::num::NonZeroU64;

use crate::ast::{
    self, Arg, Block, BlockItem, CtorKind, CtorPatternArg, Decl, ElseBranch, Expr, ExprKind,
    ImportItem, ImportKind, LetLhs, ListRest, Module, Pattern, PatternKind, PatternLit,
    RecordFieldPattern, RecordItem, TypeExpr, TypeExprKind,
};
use crate::diag::{FileId, SourceFile, SourceFileInput, SourcePositionError, Span};
use crate::lexer::{self, Trivia, TriviaKind};
use crate::operator::{self};
use crate::parser::{self, ParseOutput};

const LINE_BUDGET: usize = 100;

// ─────────────────────────── public surface ───────────────────────────

/// Validated canonical source text bound to its input origin.
///
/// There is no public constructor from unbound text: only the formatter
/// produces this type, and the private origin bytes are exact evidence that
/// the text was derived from a specific input (R-M3-12 / AGENTS.md law 1).
pub struct FormattedSource {
    text: String,
    /// Exact UTF-8 origin source that produced `text` (collision-free binding).
    origin: String,
}

impl FormattedSource {
    pub fn as_str(&self) -> &str {
        &self.text
    }
}

/// Successful format product: validated text plus all warnings.
///
/// Origin-bound: carries the private exact origin source so a
/// `ValidatedEdit` cannot bind a format product from file A to a load of
/// file B (R-M3-12 / AGENTS.md laws 1, 5, 6).
pub struct FormatResult {
    source: FormattedSource,
    warnings: Vec<FormatWarning>,
}

impl FormatResult {
    pub fn source(&self) -> &FormattedSource {
        &self.source
    }

    pub fn warnings(&self) -> &[FormatWarning] {
        &self.warnings
    }

    /// True when this product was validated against exactly `origin_bytes`
    /// (R-M3-12 origin witness — exact byte equality, not a digest).
    pub(crate) fn matches_origin_bytes(&self, origin_bytes: &[u8]) -> bool {
        self.source.origin.as_bytes() == origin_bytes
    }
}

/// One formatter warning with a typed input location.
pub struct FormatWarning {
    location: InputSourceLocation,
    kind: FormatWarningKind,
}

impl FormatWarning {
    pub fn input_location(&self) -> &InputSourceLocation {
        &self.location
    }

    pub fn kind(&self) -> &FormatWarningKind {
        &self.kind
    }
}

/// One-based Unicode-scalar input location.
pub struct InputSourceLocation {
    line: NonZeroU64,
    column: NonZeroU64,
    #[allow(dead_code)]
    offset: u32,
}

impl InputSourceLocation {
    pub fn line(&self) -> NonZeroU64 {
        self.line
    }

    pub fn column(&self) -> NonZeroU64 {
        self.column
    }

    pub fn offset(&self) -> u32 {
        self.offset
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
#[non_exhaustive]
pub enum FormatWarningKind {
    ExportedFunctionMissingReturnAnnotation { name: String },
    PropagationDoesNotTerminateBinding,
}

/// Formatter failure phase (private evidence; opaque externally).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum FormatPhase {
    SourceConstruction,
    OutputReservation,
    Worker,
    Lex,
    Parse,
    Ast,
    Carrier,
    Trivia,
    /// Catch-all for preconditions / emission arithmetic / warnings.
    Other,
}

/// Opaque formatter failure with phase, optional underlying source, and
/// first-difference evidence (M3-plan / R-M3-13).
pub struct FormatError {
    phase: FormatPhase,
    message: String,
    source: Option<Box<dyn std::error::Error + Send + Sync>>,
    evidence: Option<String>,
}

impl FormatError {
    fn new(message: impl Into<String>) -> Self {
        FormatError {
            phase: FormatPhase::Other,
            message: message.into(),
            source: None,
            evidence: None,
        }
    }

    fn with_phase(phase: FormatPhase, message: impl Into<String>) -> Self {
        FormatError {
            phase,
            message: message.into(),
            source: None,
            evidence: None,
        }
    }

    fn with_source(
        phase: FormatPhase,
        message: impl Into<String>,
        source: impl std::error::Error + Send + Sync + 'static,
    ) -> Self {
        FormatError {
            phase,
            message: message.into(),
            source: Some(Box::new(source)),
            evidence: None,
        }
    }

    fn with_evidence(
        phase: FormatPhase,
        message: impl Into<String>,
        evidence: impl Into<String>,
    ) -> Self {
        FormatError {
            phase,
            message: message.into(),
            source: None,
            evidence: Some(evidence.into()),
        }
    }

    #[cfg(test)]
    fn phase_for_test(&self) -> &'static str {
        match self.phase {
            FormatPhase::SourceConstruction => "source_construction",
            FormatPhase::OutputReservation => "output_reservation",
            FormatPhase::Worker => "worker",
            FormatPhase::Lex => "lex",
            FormatPhase::Parse => "parse",
            FormatPhase::Ast => "ast",
            FormatPhase::Carrier => "carrier",
            FormatPhase::Trivia => "trivia",
            FormatPhase::Other => "other",
        }
    }
}

impl std::fmt::Display for FormatError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{}", self.message)?;
        if let Some(ev) = &self.evidence {
            write!(f, ": {ev}")?;
        }
        Ok(())
    }
}

impl std::fmt::Debug for FormatError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("FormatError")
            .field("phase", &self.phase)
            .field("message", &self.message)
            .field("evidence", &self.evidence)
            .finish()
    }
}

impl std::error::Error for FormatError {
    fn source(&self) -> Option<&(dyn std::error::Error + 'static)> {
        self.source
            .as_ref()
            .map(|s| s.as_ref() as &(dyn std::error::Error + 'static))
    }
}

const FMT_WORKER_STACK: usize = 64 * 1024 * 1024;

/// Format a clean parse product into canonical source.
///
/// Requires empty parse diagnostics and an exact origin match between
/// `file` and `parsed`. Candidate output is re-lexed/reparsed and compared
/// (span-erased AST, raw carriers, trivia anchors) before exposure.
///
/// Deep work runs on a 64-MiB managed worker (R-M3-13); spawn/join/panic
/// failures become actionable `FormatError`s, never stack overflow abort.
pub fn format(file: &SourceFile, parsed: &ParseOutput) -> Result<FormatResult, FormatError> {
    format_module(file, parsed, parsed.module())
}

/// Format using `emit_module` as the print tree (R-M3-1).
///
/// `parsed` remains the provenance-checked parse product (origin, groups,
/// trivia). `emit_module` is typically a label-order-normalized clone of
/// `parsed.module()` after typecheck. When it is the same tree, this is
/// equivalent to [`format`].
pub fn format_module(
    file: &SourceFile,
    parsed: &ParseOutput,
    emit_module: &Module,
) -> Result<FormatResult, FormatError> {
    if !parsed.diagnostics().is_empty() {
        return Err(FormatError::with_phase(
            FormatPhase::Parse,
            "cannot format: parse diagnostics are present",
        ));
    }
    if let Err(m) = parsed.verify_source_origin(file) {
        return Err(FormatError::with_phase(
            FormatPhase::Parse,
            format!("cannot format: source origin mismatch ({m:?})"),
        ));
    }

    format_on_managed_worker(file, parsed, emit_module, false)
}

/// Spawn the 64-MiB formatter worker. `inject_reserve` is test-only.
fn format_on_managed_worker(
    file: &SourceFile,
    parsed: &ParseOutput,
    emit_module: &Module,
    inject_reserve: bool,
) -> Result<FormatResult, FormatError> {
    // Ensure the shared process hook is installed so nested-worker panics are
    // suppressed (R-M3-13). Idempotent when main already installed it.
    crate::worker::install_panic_hook();
    // Route deep recursive collection/printing/validation through a managed
    // 64-MiB worker separate from the caller's stack (R-M3-13 / M3-plan).
    // Clone emit_module so the worker can own it (scoped thread bounds).
    let emit_owned = emit_module.clone();
    std::thread::scope(|scope| {
        let builder = std::thread::Builder::new()
            .name("ono-fmt".into())
            .stack_size(FMT_WORKER_STACK);
        // Capture test injects on this thread; thread-locals are not visible
        // inside the nested worker thread.
        #[cfg(test)]
        let inject_panic = WORKER_PANIC_INJECT.with(|c| c.borrow_mut().take());
        #[cfg(test)]
        let inject_carrier = CARRIER_SOURCE_RESERVE_INJECT.with(|c| c.replace(false));
        #[cfg(test)]
        let inject_anchor = ANCHOR_SOURCE_RESERVE_INJECT.with(|c| c.replace(false));
        let handle = builder
            .spawn_scoped(scope, move || {
                crate::worker::mark_managed_worker();
                #[cfg(test)]
                {
                    if let Some(msg) = inject_panic {
                        panic!("{msg}");
                    }
                    WORKER_RESERVE_INJECT.with(|c| c.set(inject_reserve));
                    CARRIER_SOURCE_RESERVE_INJECT.with(|c| c.set(inject_carrier));
                    ANCHOR_SOURCE_RESERVE_INJECT.with(|c| c.set(inject_anchor));
                }
                #[cfg(not(test))]
                let _ = inject_reserve;
                format_on_worker(file, parsed, &emit_owned)
            })
            .map_err(|e| {
                FormatError::with_source(
                    FormatPhase::Worker,
                    format!("cannot start formatter worker: {e}"),
                    e,
                )
            })?;
        match handle.join() {
            Ok(result) => result,
            Err(payload) => {
                let msg = crate::worker::render_panic_payload(payload);
                Err(FormatError::with_phase(
                    FormatPhase::Worker,
                    format!("formatter worker panicked: {msg}"),
                ))
            }
        }
    })
}

/// Test-only: format with forced output-reservation failure on the worker.
#[cfg(test)]
pub(crate) fn format_with_reserve_failure_for_test(
    file: &SourceFile,
    parsed: &ParseOutput,
) -> Result<FormatResult, FormatError> {
    if !parsed.diagnostics().is_empty() {
        return Err(FormatError::with_phase(
            FormatPhase::Parse,
            "cannot format: parse diagnostics are present",
        ));
    }
    if let Err(m) = parsed.verify_source_origin(file) {
        return Err(FormatError::with_phase(
            FormatPhase::Parse,
            format!("cannot format: source origin mismatch ({m:?})"),
        ));
    }
    format_on_managed_worker(file, parsed, parsed.module(), true)
}

fn format_on_worker(
    file: &SourceFile,
    parsed: &ParseOutput,
    emit_module: &Module,
) -> Result<FormatResult, FormatError> {
    let warnings = collect_warnings(file, emit_module)?;

    // Premeasure with a counting pass, then fallibly reserve once and emit
    // directly into that buffer — no second proportional String (R-M3-13).
    let groups = parsed.paren_group_spans();
    let group_index = GroupIndex::build(groups);
    let measured = {
        let mut counter = printer::Printer::new_measure(file, parsed.trivia(), &group_index)?;
        counter.emit_module(emit_module)?;
        counter.measured_len()?
    };
    if measured > u32::MAX as usize {
        return Err(FormatError::with_phase(
            FormatPhase::OutputReservation,
            "formatted output exceeds the u32 source-size limit",
        ));
    }
    let buf = reserve_formatter_buffer(measured)?;
    let mut printer = printer::Printer::new_emit(file, parsed.trivia(), &group_index, buf)?;
    printer.emit_module(emit_module)?;
    let candidate = printer.finish()?;
    if candidate.len() != measured && !(candidate.is_empty() && measured == 0) {
        // Cap/pop of trailing blanks can shrink below measure by a few LFs;
        // never allow growth past the reserved measurement.
        if candidate.len() > measured {
            return Err(FormatError::with_phase(
                FormatPhase::Other,
                format!(
                    "formatter emission exceeded premeasured size (measured {measured}, emitted {})",
                    candidate.len()
                ),
            ));
        }
    }

    // Semantic truth for reparse is the emit tree (may be label-reordered).
    validate_candidate(file, parsed, emit_module, &candidate)?;

    Ok(FormatResult {
        source: FormattedSource {
            text: candidate,
            origin: file.text().to_owned(),
        },
        warnings,
    })
}

// ─────────────────────────── validation ───────────────────────────

fn validate_candidate(
    file: &SourceFile,
    original: &ParseOutput,
    expected_module: &Module,
    candidate: &str,
) -> Result<(), FormatError> {
    // Whole-source R-M3-3/R-M3-9 whitespace-only equivalence: nonempty
    // whitespace/BOM-only input formats to `"\n"`; do not compare trivia of
    // the empty module against the single-LF blank representation.
    if expected_module.imports.is_empty()
        && expected_module.decls.is_empty()
        && is_whitespace_only_source(file.text())
        && candidate == "\n"
    {
        return Ok(());
    }
    if file.text().is_empty() && candidate.is_empty() {
        return Ok(());
    }

    let cand_file = SourceFile::new(SourceFileInput {
        id: FileId(0),
        name: file.name().to_os_string(),
        text: candidate.to_string(),
    })
    .map_err(|e| {
        FormatError::with_source(
            FormatPhase::SourceConstruction,
            format!("candidate source construction failed: {e}"),
            e,
        )
    })?;

    let lexed = lexer::lex(&cand_file);
    if !lexed.diagnostics().is_empty() {
        return Err(FormatError::with_phase(
            FormatPhase::Lex,
            format!(
                "formatted candidate has lex diagnostics: {}",
                lexed.diagnostics()[0].message
            ),
        ));
    }
    let reparsed = parser::parse(&cand_file, lexed).map_err(|e| {
        FormatError::with_phase(
            FormatPhase::Parse,
            format!("formatted candidate failed reparse gate: {e}"),
        )
    })?;
    if !reparsed.diagnostics().is_empty() {
        return Err(FormatError::with_phase(
            FormatPhase::Parse,
            format!(
                "formatted candidate has parse diagnostics: {}",
                reparsed.diagnostics()[0].message
            ),
        ));
    }

    // Compare against the emit tree (may be declaration-order label permuted).
    // Normalize pure-return if/else → early-return (formatter canonical shape)
    // on both sides so eliding `else` does not fail the structure gate.
    let mut left = expected_module.clone();
    let mut right = reparsed.module().clone();
    ast::elide_return_else_in_module(&mut left);
    ast::elide_return_else_in_module(&mut right);
    // R-FMT-RESULT-TRY: identity-Err Result matches normalize to try-form.
    ast::elide_result_try_in_module(&mut left);
    ast::elide_result_try_in_module(&mut right);
    // R-FMT-COND-ARM: pure if/else produce, form-3 early-return, and ternary
    // are one equivalence class (match arms + expression-position value if).
    ast::elide_pure_cond_arm_to_ternary_in_module(&mut left);
    ast::elide_pure_cond_arm_to_ternary_in_module(&mut right);
    // R-ARG-PUN: `label: label` prints as bare `label` — normalize both trees.
    ast::elide_arg_puns_in_module(&mut left);
    ast::elide_arg_puns_in_module(&mut right);
    // R-FMT-PIPE-CHAIN: nested unary labeled calls ↔ left-assoc `|>` pipelines.
    ast::elide_unary_of_chain_to_pipe_in_module(&mut left);
    ast::elide_unary_of_chain_to_pipe_in_module(&mut right);
    // R-FMT-DICT-FROM: `dict.from(entries: [Entry…])` ↔ `{ key: value, … }`.
    ast::elide_dict_from_to_lit_in_module(&mut left);
    ast::elide_dict_from_to_lit_in_module(&mut right);
    ast::strip_spans(&mut left);
    ast::strip_spans(&mut right);
    if left != right {
        return Err(FormatError::with_evidence(
            FormatPhase::Ast,
            "formatted candidate does not preserve span-erased AST (order or structure)",
            first_ast_difference(&left, &right),
        ));
    }

    // Raw carriers (numeric/string/template/pattern spellings) must match
    // byte-for-byte under the same AST walk order (R-M3-9 / PLAN.md).
    // Walk the expected emit tree; spans still point into the original source.
    let left_carriers = collect_raw_carriers(file.text(), expected_module)?;
    let right_carriers = collect_raw_carriers(cand_file.text(), reparsed.module())?;
    if left_carriers != right_carriers {
        return Err(FormatError::with_evidence(
            FormatPhase::Carrier,
            "formatted candidate does not preserve raw literal/template carriers",
            first_seq_difference(&left_carriers, &right_carriers, |c| {
                format!("{}:{:?}", c.role, c.bytes)
            }),
        ));
    }

    // Stable trivia: kind + payload + line class + role (+ erased group), in
    // relative order (R-M3-9). AST **path** is not compared — R-FMT-EARLY-RETURN
    // rewrites `if`/`else` into sequenced statements, which renames paths
    // (e.g. `.else.item.N` → `.item.N`) without moving comment payloads.
    // Use the original parse module for anchors (source positions); reordered
    // labeled args keep the same arg node spans, so relative anchors hold when
    // only order changes.
    let left_trivia = stable_trivia_anchors(
        file.text(),
        original.trivia(),
        original.module(),
        original.paren_group_spans(),
    )?;
    let right_trivia = stable_trivia_anchors(
        cand_file.text(),
        reparsed.trivia(),
        reparsed.module(),
        reparsed.paren_group_spans(),
    )?;
    if !trivia_anchors_equivalent(&left_trivia, &right_trivia) {
        return Err(FormatError::with_evidence(
            FormatPhase::Trivia,
            "formatted candidate does not preserve trivia anchors (comment/doc/blank)",
            first_seq_difference(&left_trivia, &right_trivia, |t| {
                format!(
                    "{}/{}#{:?}:{:?}",
                    t.anchor.path, t.anchor.role, t.anchor.erased_group, t.payload
                )
            }),
        ));
    }

    // Doc attachment on declarations must not move.
    let left_docs = collect_decl_docs(expected_module);
    let right_docs = collect_decl_docs(reparsed.module());
    if left_docs != right_docs {
        return Err(FormatError::with_evidence(
            FormatPhase::Ast,
            "formatted candidate does not preserve doc attachment",
            first_seq_difference(&left_docs, &right_docs, |d| format!("{d:?}")),
        ));
    }

    Ok(())
}

fn first_ast_difference(left: &Module, right: &Module) -> String {
    if left.imports.len() != right.imports.len() {
        return format!(
            "path module.imports: length left={} right={}",
            left.imports.len(),
            right.imports.len()
        );
    }
    for (i, (a, b)) in left.imports.iter().zip(right.imports.iter()).enumerate() {
        if a != b {
            return format!("path module.imports[{i}]: import kind/structure mismatch");
        }
    }
    if left.decls.len() != right.decls.len() {
        return format!(
            "path module.decls: length left={} right={}",
            left.decls.len(),
            right.decls.len()
        );
    }
    for (i, (a, b)) in left.decls.iter().zip(right.decls.iter()).enumerate() {
        if let Some(d) = first_decl_difference(a, b, &format!("module.decls[{i}]")) {
            return d;
        }
    }
    "path module: span-erased modules differ (no field-level mismatch isolated)".into()
}

fn first_decl_difference(left: &Decl, right: &Decl, path: &str) -> Option<String> {
    use std::mem::discriminant;
    if discriminant(left) != discriminant(right) {
        return Some(format!(
            "path {path}: decl kind mismatch left={} right={}",
            decl_kind_name(left),
            decl_kind_name(right)
        ));
    }
    match (left, right) {
        (Decl::Let(a), Decl::Let(b)) => {
            if a.name != b.name {
                return Some(format!("path {path}.name: binding name mismatch"));
            }
            if a.annotation != b.annotation {
                return Some(format!("path {path}.annotation: type mismatch"));
            }
            first_expr_difference(&a.value, &b.value, &format!("{path}.value"))
        }
        (Decl::Function(a), Decl::Function(b)) => {
            if a.name != b.name
                || a.params != b.params
                || a.return_type != b.return_type
                || a.generics != b.generics
            {
                return Some(format!("path {path}: function header mismatch"));
            }
            first_block_difference(&a.body, &b.body, &format!("{path}.body"))
        }
        (Decl::Test(a), Decl::Test(b)) => {
            first_block_difference(&a.body, &b.body, &format!("{path}.body"))
        }
        (a, b) if a != b => Some(format!("path {path}: declaration structure mismatch")),
        _ => None,
    }
}

fn decl_kind_name(d: &Decl) -> &'static str {
    match d {
        Decl::Function(_) => "Function",
        Decl::TypeAdt(_) => "TypeAdt",
        Decl::TypeAbstract(_) => "TypeAbstract",
        Decl::TypeSubset(_) => "TypeSubset",
        Decl::Let(_) => "Let",
        Decl::Extern(_) => "Extern",
        Decl::Test(_) => "Test",
    }
}

fn first_block_difference(left: &Block, right: &Block, path: &str) -> Option<String> {
    if left.items.len() != right.items.len() {
        return Some(format!(
            "path {path}.items: length left={} right={}",
            left.items.len(),
            right.items.len()
        ));
    }
    for (i, (a, b)) in left.items.iter().zip(right.items.iter()).enumerate() {
        match (a, b) {
            (BlockItem::Expr(e1), BlockItem::Expr(e2)) => {
                if let Some(d) = first_expr_difference(e1, e2, &format!("{path}.items[{i}]")) {
                    return Some(d);
                }
            }
            (BlockItem::Let(l1), BlockItem::Let(l2)) => {
                if l1.lhs != l2.lhs {
                    return Some(format!("path {path}.items[{i}].lhs: mismatch"));
                }
                if let Some(d) =
                    first_expr_difference(&l1.value, &l2.value, &format!("{path}.items[{i}].value"))
                {
                    return Some(d);
                }
            }
            _ => {
                return Some(format!("path {path}.items[{i}]: block item kind mismatch"));
            }
        }
    }
    None
}

fn first_expr_difference(left: &Expr, right: &Expr, path: &str) -> Option<String> {
    use std::mem::discriminant;
    if discriminant(&left.kind) != discriminant(&right.kind) {
        return Some(format!(
            "path {path}: expr kind left={} right={}",
            expr_kind_name(&left.kind),
            expr_kind_name(&right.kind)
        ));
    }
    match (&left.kind, &right.kind) {
        (
            ExprKind::Binary {
                op: o1,
                lhs: l1,
                rhs: r1,
            },
            ExprKind::Binary {
                op: o2,
                lhs: l2,
                rhs: r2,
            },
        ) => {
            if o1 != o2 {
                return Some(format!("path {path}.op: binary op mismatch"));
            }
            if let Some(d) = first_expr_difference(l1, l2, &format!("{path}.lhs")) {
                return Some(d);
            }
            first_expr_difference(r1, r2, &format!("{path}.rhs"))
        }
        (
            ExprKind::Pipe {
                op: o1,
                subject: s1,
                stage: t1,
            },
            ExprKind::Pipe {
                op: o2,
                subject: s2,
                stage: t2,
            },
        ) => {
            if o1 != o2 {
                return Some(format!("path {path}.op: pipe op mismatch"));
            }
            if let Some(d) = first_expr_difference(s1, s2, &format!("{path}.subject")) {
                return Some(d);
            }
            first_expr_difference(t1, t2, &format!("{path}.stage"))
        }
        (ExprKind::Unary { op: o1, operand: a }, ExprKind::Unary { op: o2, operand: b }) => {
            if o1 != o2 {
                return Some(format!("path {path}.op: unary op mismatch"));
            }
            first_expr_difference(a, b, &format!("{path}.operand"))
        }
        (ExprKind::Propagate(a), ExprKind::Propagate(b))
        | (ExprKind::Await(a), ExprKind::Await(b))
        | (ExprKind::Return(a), ExprKind::Return(b))
        | (ExprKind::Produce(a), ExprKind::Produce(b))
        | (ExprKind::Panic(a), ExprKind::Panic(b))
        | (ExprKind::Inspect(a), ExprKind::Inspect(b)) => {
            first_expr_difference(a, b, &format!("{path}.inner"))
        }
        (ExprKind::Field { base: b1, name: n1 }, ExprKind::Field { base: b2, name: n2 })
        | (ExprKind::OptField { base: b1, name: n1 }, ExprKind::OptField { base: b2, name: n2 }) => {
            if n1.name != n2.name {
                return Some(format!("path {path}.name: field name mismatch"));
            }
            first_expr_difference(b1, b2, &format!("{path}.base"))
        }
        (
            ExprKind::Index {
                base: b1,
                index: i1,
            },
            ExprKind::Index {
                base: b2,
                index: i2,
            },
        ) => {
            if let Some(d) = first_expr_difference(b1, b2, &format!("{path}.base")) {
                return Some(d);
            }
            first_expr_difference(i1, i2, &format!("{path}.index"))
        }
        (
            ExprKind::Call {
                callee: c1,
                args: a1,
            },
            ExprKind::Call {
                callee: c2,
                args: a2,
            },
        ) => {
            if let Some(d) = first_expr_difference(c1, c2, &format!("{path}.callee")) {
                return Some(d);
            }
            if a1.len() != a2.len() {
                return Some(format!(
                    "path {path}.args: length left={} right={}",
                    a1.len(),
                    a2.len()
                ));
            }
            for (i, (x, y)) in a1.iter().zip(a2.iter()).enumerate() {
                if x != y {
                    return Some(format!("path {path}.args[{i}]: argument mismatch"));
                }
            }
            None
        }
        (ExprKind::DictLit(a), ExprKind::DictLit(b)) => {
            if a.len() != b.len() {
                return Some(format!(
                    "path {path}.entries: length left={} right={}",
                    a.len(),
                    b.len()
                ));
            }
            for (i, (x, y)) in a.iter().zip(b.iter()).enumerate() {
                if let Some(d) =
                    first_expr_difference(&x.key, &y.key, &format!("{path}.entries[{i}].key"))
                {
                    return Some(d);
                }
                if let Some(d) =
                    first_expr_difference(&x.value, &y.value, &format!("{path}.entries[{i}].value"))
                {
                    return Some(d);
                }
            }
            None
        }
        (ExprKind::List(a), ExprKind::List(b)) => {
            if a.len() != b.len() {
                return Some(format!(
                    "path {path}.elems: length left={} right={}",
                    a.len(),
                    b.len()
                ));
            }
            for (i, (x, y)) in a.iter().zip(b.iter()).enumerate() {
                if let Some(d) = first_expr_difference(x, y, &format!("{path}.elems[{i}]")) {
                    return Some(d);
                }
            }
            None
        }
        (ExprKind::Block(a), ExprKind::Block(b)) => {
            first_block_difference(a, b, &format!("{path}.block"))
        }
        (ExprKind::Var(a), ExprKind::Var(b)) | (ExprKind::CtorName(a), ExprKind::CtorName(b)) => {
            if a != b {
                Some(format!("path {path}: name left={a:?} right={b:?}"))
            } else {
                None
            }
        }
        (ExprKind::Int(a), ExprKind::Int(b)) => {
            if a != b {
                Some(format!("path {path}: int left={a:?} right={b:?}"))
            } else {
                None
            }
        }
        (a, b) if a != b => Some(format!(
            "path {path}: expr structure mismatch kind={}",
            expr_kind_name(a)
        )),
        _ => None,
    }
}

fn expr_kind_name(k: &ExprKind) -> &'static str {
    match k {
        ExprKind::Int(_) => "Int",
        ExprKind::Float(_) => "Float",
        ExprKind::Str(_) => "Str",
        ExprKind::Bool(_) => "Bool",
        ExprKind::Void => "Void",
        ExprKind::Var(_) => "Var",
        ExprKind::CtorName(_) => "CtorName",
        ExprKind::Template(_) => "Template",
        ExprKind::Field { .. } => "Field",
        ExprKind::OptField { .. } => "OptField",
        ExprKind::Index { .. } => "Index",
        ExprKind::List(_) => "List",
        ExprKind::Record(_) => "Record",
        ExprKind::DictLit(_) => "DictLit",
        ExprKind::Call { .. } => "Call",
        ExprKind::Binary { .. } => "Binary",
        ExprKind::Pipe { .. } => "Pipe",
        ExprKind::Unary { .. } => "Unary",
        ExprKind::Propagate(_) => "Propagate",
        ExprKind::Ternary { .. } => "Ternary",
        ExprKind::Await(_) => "Await",
        ExprKind::Return(_) => "Return",
        ExprKind::Produce(_) => "Produce",
        ExprKind::Panic(_) => "Panic",
        ExprKind::Inspect(_) => "Inspect",
        ExprKind::Lambda { .. } => "Lambda",
        ExprKind::Block(_) => "Block",
        ExprKind::If(_) => "If",
        ExprKind::Match { .. } => "Match",
    }
}

fn first_seq_difference<T: PartialEq, F: Fn(&T) -> String>(
    left: &[T],
    right: &[T],
    show: F,
) -> String {
    let n = left.len().min(right.len());
    for i in 0..n {
        if left[i] != right[i] {
            return format!(
                "index {i}: left={} right={}",
                show(&left[i]),
                show(&right[i])
            );
        }
    }
    format!("length mismatch: left={} right={}", left.len(), right.len())
}

/// One raw carrier payload in AST walk order.
#[derive(Debug, Clone, PartialEq, Eq)]
struct RawCarrier {
    role: &'static str,
    bytes: String,
}

fn collect_raw_carriers(text: &str, module: &Module) -> Result<Vec<RawCarrier>, FormatError> {
    let tokens = lex_tokens_for_carriers(text)?;
    let mut out = Vec::new();
    for imp in &module.imports {
        push_string_lit_carrier(text, &imp.path, &mut out);
    }
    for decl in &module.decls {
        collect_decl_carriers(text, decl, &tokens, &mut out);
    }
    Ok(out)
}

fn push_span_carrier(text: &str, span: Span, role: &'static str, out: &mut Vec<RawCarrier>) {
    let start = span.start as usize;
    let end = span.end as usize;
    if start <= end
        && end <= text.len()
        && text.is_char_boundary(start)
        && text.is_char_boundary(end)
    {
        // Token-span carriers are already tight; do not peel (PLAN.md).
        out.push(RawCarrier {
            role,
            bytes: text[start..end].to_string(),
        });
    }
}

fn push_string_lit_carrier(text: &str, lit: &ast::StringLit, out: &mut Vec<RawCarrier>) {
    push_span_carrier(text, lit.span, "string", out);
}

/// Provenance-verified literal token spans inside a (possibly widened) node
/// span. Parenthesis erasure widens Int/Float/Str expression spans through
/// groups; carriers must still come from the literal token (PLAN.md / R-M3-9).
///
/// Tokens are source-ordered; lookup is a bounded range walk from the first
/// token with `start >= outer.start` (monotone / O(log N + K) per query).
fn literal_token_span_within(
    tokens: &[crate::token::Token],
    outer: Span,
    pred: impl Fn(&crate::token::TokenKind) -> bool,
) -> Option<Span> {
    #[cfg(test)]
    {
        return LITERAL_TOKEN_INSPECTS
            .with(|c| literal_token_span_within_counted(tokens, outer, pred, Some(c)));
    }
    #[cfg(not(test))]
    {
        literal_token_span_within_counted(tokens, outer, pred, None)
    }
}

fn literal_token_span_within_counted(
    tokens: &[crate::token::Token],
    outer: Span,
    pred: impl Fn(&crate::token::TokenKind) -> bool,
    inspect_counter: Option<&std::cell::Cell<u64>>,
) -> Option<Span> {
    // First token that could sit inside `outer` (monotone binary search).
    let start_i = tokens.partition_point(|t| t.span.start < outer.start);
    let mut best: Option<Span> = None;
    for t in &tokens[start_i..] {
        if let Some(c) = inspect_counter {
            c.set(c.get().saturating_add(1));
        }
        if t.span.start >= outer.end {
            break;
        }
        if t.span.end <= outer.end && pred(&t.kind) {
            match best {
                None => best = Some(t.span),
                Some(prev) => {
                    // Prefer the tightest match; on equal width keep the
                    // leftmost so a one-byte closer `)` cannot beat `1`
                    // (R-M3-9 / grouped-literal boundary discovery).
                    let tw = t.span.end - t.span.start;
                    let pw = prev.end - prev.start;
                    if tw < pw || (tw == pw && t.span.start < prev.start) {
                        best = Some(t.span);
                    }
                }
            }
        }
    }
    best
}

#[cfg(test)]
thread_local! {
    static LITERAL_TOKEN_INSPECTS: std::cell::Cell<u64> = const { std::cell::Cell::new(0) };
    static TRIVIA_RANGE_INSPECTS: std::cell::Cell<u64> = const { std::cell::Cell::new(0) };
}

/// Token-kind predicate matching a literal expression AST variant.
fn literal_kind_pred(expr: &Expr) -> Option<fn(&crate::token::TokenKind) -> bool> {
    match &expr.kind {
        ExprKind::Int(_) => Some(|k| matches!(k, crate::token::TokenKind::Int(_))),
        ExprKind::Float(_) => Some(|k| matches!(k, crate::token::TokenKind::Float(_))),
        ExprKind::Str(_) => Some(|k| matches!(k, crate::token::TokenKind::Str(_))),
        _ => None,
    }
}

/// Raw spelling of a string expression for print / measure / carrier gates.
///
/// Prefer a provenance-matched `Str` token whose **cooked** value equals the
/// AST string (group-widened spans still resolve to the real token). When no
/// such token exists — invented nodes from desugars (R-JSX tag/attr names,
/// coerced attr values) — synthesize a double-quoted literal so the printer
/// never slices unrelated source bytes (`class`, first string in a JSX
/// subtree, …).
pub(crate) fn string_literal_spelling(
    text: &str,
    tokens: &[crate::token::Token],
    outer: Span,
    value: &str,
) -> String {
    if let Some(span) = matching_str_token_span(tokens, outer, value) {
        let start = span.start as usize;
        let end = span.end as usize;
        if start <= end
            && end <= text.len()
            && text.is_char_boundary(start)
            && text.is_char_boundary(end)
        {
            return text[start..end].to_string();
        }
    }
    synthesize_string_literal(value)
}

/// Span of a `Str` token inside `outer` whose cooked payload equals `value`.
fn matching_str_token_span(
    tokens: &[crate::token::Token],
    outer: Span,
    value: &str,
) -> Option<Span> {
    let start_i = tokens.partition_point(|t| t.span.start < outer.start);
    let mut best: Option<Span> = None;
    for t in &tokens[start_i..] {
        if t.span.start >= outer.end {
            break;
        }
        if t.span.end > outer.end {
            continue;
        }
        let crate::token::TokenKind::Str(s) = &t.kind else {
            continue;
        };
        if s != value {
            continue;
        }
        match best {
            None => best = Some(t.span),
            Some(prev) => {
                let tw = t.span.end - t.span.start;
                let pw = prev.end - prev.start;
                if tw < pw || (tw == pw && t.span.start < prev.start) {
                    best = Some(t.span);
                }
            }
        }
    }
    best
}

/// Double-quoted literal spelling for an invented string (escapes: `\n \t \\ \" \u{…}`).
fn synthesize_string_literal(value: &str) -> String {
    let mut out = String::with_capacity(value.len() + 2);
    out.push('"');
    for c in value.chars() {
        match c {
            '\\' => out.push_str("\\\\"),
            '"' => out.push_str("\\\""),
            '\n' => out.push_str("\\n"),
            '\t' => out.push_str("\\t"),
            c if (c as u32) < 0x20 || c == '\u{7f}' => {
                out.push_str(&format!("\\u{{{:X}}}", c as u32));
            }
            c => out.push(c),
        }
    }
    out.push('"');
    out
}

fn lex_tokens_for_carriers(text: &str) -> Result<Vec<crate::token::Token>, FormatError> {
    // Test-only: inject line-index reservation refusal for carrier provenance
    // reconstruction (R-M3-13). Absent from production builds.
    #[cfg(test)]
    if CARRIER_SOURCE_RESERVE_INJECT.with(|c| c.replace(false)) {
        return Err(FormatError::with_phase(
            FormatPhase::SourceConstruction,
            "cannot reserve the source line index: injected carrier provenance refusal",
        ));
    }
    let file = SourceFile::new(SourceFileInput {
        id: FileId(0),
        name: "carrier".into(),
        text: text.to_string(),
    })
    .map_err(|e| {
        FormatError::with_source(
            FormatPhase::SourceConstruction,
            format!("carrier provenance source construction failed: {e}"),
            e,
        )
    })?;
    let lexed = lexer::lex(&file);
    if !lexed.diagnostics().is_empty() {
        return Err(FormatError::with_phase(
            FormatPhase::Lex,
            format!(
                "carrier provenance lex failed: {}",
                lexed.diagnostics()[0].message
            ),
        ));
    }
    Ok(lexed.tokens().to_vec())
}

/// Install a one-shot line-index reservation failure for the next carrier
/// provenance reconstruction. Test-only; production builds do not compile this.
#[cfg(test)]
pub(crate) fn inject_carrier_source_reserve_failure_for_test() {
    CARRIER_SOURCE_RESERVE_INJECT.with(|c| c.set(true));
}

/// Install a one-shot line-index reservation failure for the next trivia-anchor
/// reconstruction (after carrier validation). Test-only; absent from production.
#[cfg(test)]
pub(crate) fn inject_anchor_source_reserve_failure_for_test() {
    ANCHOR_SOURCE_RESERVE_INJECT.with(|c| c.set(true));
}

fn collect_decl_carriers(
    text: &str,
    decl: &Decl,
    tokens: &[crate::token::Token],
    out: &mut Vec<RawCarrier>,
) {
    match decl {
        Decl::Function(f) => {
            collect_block_carriers(text, &f.body, tokens, out);
        }
        Decl::TypeAdt(_) | Decl::TypeAbstract(_) | Decl::TypeSubset(_) => {}
        Decl::Let(l) => collect_expr_carriers(text, &l.value, tokens, out),
        Decl::Extern(e) => push_string_lit_carrier(text, &e.module, out),
        Decl::Test(t) => {
            push_string_lit_carrier(text, &t.name, out);
            collect_block_carriers(text, &t.body, tokens, out);
        }
    }
}

fn collect_block_carriers(
    text: &str,
    block: &Block,
    tokens: &[crate::token::Token],
    out: &mut Vec<RawCarrier>,
) {
    for item in &block.items {
        match item {
            BlockItem::Let(l) => collect_expr_carriers(text, &l.value, tokens, out),
            BlockItem::Expr(e) => collect_expr_carriers(text, e, tokens, out),
        }
    }
}

fn collect_expr_carriers(
    text: &str,
    expr: &Expr,
    tokens: &[crate::token::Token],
    out: &mut Vec<RawCarrier>,
) {
    match &expr.kind {
        ExprKind::Int(_) => {
            let span = literal_token_span_within(tokens, expr.span, |k| {
                matches!(k, crate::token::TokenKind::Int(_))
            })
            .unwrap_or(expr.span);
            push_span_carrier(text, span, "int", out);
        }
        ExprKind::Float(_) => {
            let span = literal_token_span_within(tokens, expr.span, |k| {
                matches!(k, crate::token::TokenKind::Float(_))
            })
            .unwrap_or(expr.span);
            push_span_carrier(text, span, "float", out);
        }
        ExprKind::Str(s) => {
            out.push(RawCarrier {
                role: "string",
                bytes: string_literal_spelling(text, tokens, expr.span, s),
            });
        }
        ExprKind::Template(t) => {
            push_span_carrier(text, t.head.span, "template_head", out);
            for (hole, part) in &t.rest {
                collect_expr_carriers(text, hole, tokens, out);
                push_span_carrier(text, part.span, "template_part", out);
            }
        }
        ExprKind::Field { base, .. }
        | ExprKind::OptField { base, .. }
        | ExprKind::Unary { operand: base, .. }
        | ExprKind::Propagate(base)
        | ExprKind::Await(base)
        | ExprKind::Return(base)
        | ExprKind::Produce(base)
        | ExprKind::Panic(base)
        | ExprKind::Inspect(base) => collect_expr_carriers(text, base, tokens, out),
        ExprKind::Index { base, index } => {
            collect_expr_carriers(text, base, tokens, out);
            collect_expr_carriers(text, index, tokens, out);
        }
        ExprKind::Binary { lhs, rhs, .. }
        | ExprKind::Pipe {
            subject: lhs,
            stage: rhs,
            ..
        } => {
            collect_expr_carriers(text, lhs, tokens, out);
            collect_expr_carriers(text, rhs, tokens, out);
        }
        ExprKind::Ternary {
            cond,
            then_branch,
            else_branch,
        } => {
            collect_expr_carriers(text, cond, tokens, out);
            collect_expr_carriers(text, then_branch, tokens, out);
            collect_expr_carriers(text, else_branch, tokens, out);
        }
        ExprKind::Call { callee, args } => {
            collect_expr_carriers(text, callee, tokens, out);
            for a in args {
                match a {
                    Arg::Labeled { value, .. } | Arg::Bare(value) | Arg::Spread(value) => {
                        collect_expr_carriers(text, value, tokens, out);
                    }
                }
            }
        }
        ExprKind::List(els) => {
            for e in els {
                collect_expr_carriers(text, e, tokens, out);
            }
        }
        ExprKind::Record(items) => {
            for item in items {
                match item {
                    RecordItem::Field { value, .. } | RecordItem::Spread(value) => {
                        collect_expr_carriers(text, value, tokens, out);
                    }
                }
            }
        }
        ExprKind::DictLit(entries) => {
            for e in entries {
                collect_expr_carriers(text, &e.key, tokens, out);
                collect_expr_carriers(text, &e.value, tokens, out);
            }
        }
        ExprKind::Lambda { body, .. } => collect_expr_carriers(text, body, tokens, out),
        ExprKind::Block(b) => collect_block_carriers(text, b, tokens, out),
        ExprKind::If(i) => {
            collect_expr_carriers(text, &i.cond, tokens, out);
            collect_block_carriers(text, &i.then, tokens, out);
            if let Some(e) = &i.else_ {
                match e {
                    ElseBranch::Block(b) => collect_block_carriers(text, b, tokens, out),
                    ElseBranch::If(inner) => {
                        collect_expr_carriers(
                            text,
                            &Expr {
                                span: i.cond.span,
                                kind: ExprKind::If(inner.as_ref().clone()),
                            },
                            tokens,
                            out,
                        );
                    }
                }
            }
        }
        ExprKind::Match {
            scrutinee, arms, ..
        } => {
            collect_expr_carriers(text, scrutinee, tokens, out);
            for arm in arms {
                collect_pattern_carriers(text, &arm.pattern, tokens, out);
                if let Some(g) = &arm.guard {
                    collect_expr_carriers(text, g, tokens, out);
                }
                collect_expr_carriers(text, &arm.body, tokens, out);
            }
        }
        ExprKind::Bool(_) | ExprKind::Void | ExprKind::Var(_) | ExprKind::CtorName(_) => {}
    }
}

fn collect_pattern_carriers(
    text: &str,
    p: &Pattern,
    tokens: &[crate::token::Token],
    out: &mut Vec<RawCarrier>,
) {
    match &p.kind {
        PatternKind::Literal(PatternLit::Int(_)) => {
            let span = literal_token_span_within(tokens, p.span, |k| {
                matches!(k, crate::token::TokenKind::Int(_))
            })
            .unwrap_or(p.span);
            push_span_carrier(text, span, "pattern_lit", out);
        }
        PatternKind::Literal(PatternLit::Str(_)) => {
            let span = literal_token_span_within(tokens, p.span, |k| {
                matches!(k, crate::token::TokenKind::Str(_))
            })
            .unwrap_or(p.span);
            push_span_carrier(text, span, "pattern_lit", out);
        }
        PatternKind::Ctor(c) => {
            for a in &c.args {
                match a {
                    CtorPatternArg::Named { pattern, .. } | CtorPatternArg::Bare(pattern) => {
                        collect_pattern_carriers(text, pattern, tokens, out);
                    }
                }
            }
        }
        PatternKind::Record(r) => {
            for f in &r.fields {
                if let RecordFieldPattern::Named { pattern, .. } = f {
                    collect_pattern_carriers(text, pattern, tokens, out);
                }
            }
        }
        PatternKind::List(l) => {
            for e in &l.elements {
                collect_pattern_carriers(text, e, tokens, out);
            }
        }
        PatternKind::As { inner, .. } => collect_pattern_carriers(text, inner, tokens, out),
        PatternKind::Or(alts) => {
            for a in alts {
                collect_pattern_carriers(text, a, tokens, out);
            }
        }
        PatternKind::Wildcard | PatternKind::Binding(_) | PatternKind::Literal(_) => {}
    }
}

/// Stable trivia representation independent of byte offsets (R-M3-9).
/// Compared by AST-path + token-role + erased-group syntax anchor, payload,
/// and line class — not by absolute byte offsets.
#[derive(Debug, Clone, PartialEq, Eq)]
struct StableTrivia {
    anchor: SyntaxAnchor,
    kind: StableTriviaKind,
    /// OwnLine vs Eol (same physical line as a preceding construct).
    line_class: TriviaLineClass,
    payload: String,
}

/// Equality for format validation: ignore AST path (moves under R-FMT-EARLY-RETURN).
///
/// **Blank lines are layout-owned** (R-FMT-EARLY-RETURN blank after early-exit
/// incomplete `if`): the formatter may insert blanks that were not in the
/// source. Comment and doc trivia still match kind/payload/line class/role
/// (and erased group) in relative order — blanks are filtered out of both
/// sides before compare so inventing or collapsing pure blanks does not fail
/// the gate. Cap-at-one emission still applies when printing.
fn trivia_anchors_equivalent(left: &[StableTrivia], right: &[StableTrivia]) -> bool {
    let non_blank = |t: &&StableTrivia| !matches!(t.kind, StableTriviaKind::BlankLine);
    let left: Vec<&StableTrivia> = left.iter().filter(non_blank).collect();
    let right: Vec<&StableTrivia> = right.iter().filter(non_blank).collect();
    if left.len() != right.len() {
        return false;
    }
    left.iter().zip(right.iter()).all(|(a, b)| {
        a.kind == b.kind
            && a.line_class == b.line_class
            && a.payload == b.payload
            && a.anchor.role == b.anchor.role
            && a.anchor.erased_group == b.anchor.erased_group
    })
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct SyntaxAnchor {
    /// Dot-separated AST path (e.g. `decl.0.extern.fn.1`).
    path: String,
    /// Token / boundary role within that construct (including delimiter
    /// roles such as `colon`, `comma`, `opener`, `closer`, and
    /// `ListElementTerminator` for optional trailing commas).
    role: &'static str,
    /// Nested erased-group occurrence identity along this path (R-M3-9).
    /// Distinguishes `(a)` from nested `((a))` when AST kinds match.
    erased_group: Option<u32>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum TriviaLineClass {
    OwnLine,
    Eol,
}

#[derive(Debug, Clone, PartialEq, Eq)]
enum StableTriviaKind {
    Comment,
    DocComment,
    BlankLine,
}

fn stable_trivia_anchors(
    text: &str,
    trivia: &[Trivia],
    module: &Module,
    paren_groups: &std::collections::HashSet<(u32, u32)>,
) -> Result<Vec<StableTrivia>, FormatError> {
    // Test-only: inject line-index reservation refusal specifically for
    // trivia-anchor reconstruction after carrier validation (R-M3-13).
    #[cfg(test)]
    if ANCHOR_SOURCE_RESERVE_INJECT.with(|c| c.replace(false)) {
        return Err(FormatError::with_phase(
            FormatPhase::SourceConstruction,
            "cannot reserve the source line index: injected trivia-anchor provenance refusal",
        ));
    }
    let group_index = GroupIndex::build(paren_groups);
    // Only retained group shells participate in SyntaxAnchor erased_group ids
    // so peeling an unretained outer/inner layer cannot renumber a named
    // boundary (R-M3-9 peel stability).
    let tokens = lex_tokens_for_carriers(text)?;
    let retained_groups = retained_group_spans(text, trivia, &tokens, paren_groups);
    let landmarks = collect_syntax_landmarks(text, module, &group_index, &retained_groups);
    // Monotone source-order merge (PLAN.md): O(T + L) total, not O(T·L).
    // Landmarks are sorted by offset; trivia is source-ordered.
    let mut eol_i = 0usize; // next landmark candidate for EOL attachment
    let mut start_i = 0usize; // next start landmark for leading attachment
    let mut out = Vec::new();
    for t in trivia {
        let (kind, payload) = match t.kind {
            TriviaKind::BlankLine => (StableTriviaKind::BlankLine, String::new()),
            TriviaKind::Comment | TriviaKind::DocComment => {
                let start = t.span.start as usize;
                let end = t.span.end as usize;
                if start > end
                    || end > text.len()
                    || !text.is_char_boundary(start)
                    || !text.is_char_boundary(end)
                {
                    continue;
                }
                (
                    if t.kind == TriviaKind::DocComment {
                        StableTriviaKind::DocComment
                    } else {
                        StableTriviaKind::Comment
                    },
                    text[start..end].to_string(),
                )
            }
        };
        let (anchor, line_class) =
            anchor_for_trivia_indexed(text, t, &landmarks, &mut eol_i, &mut start_i);
        out.push(StableTrivia {
            anchor,
            kind,
            line_class,
            payload,
        });
    }
    Ok(out)
}

/// Landmark at a source offset used to assign trivia to a syntax role.
#[derive(Debug, Clone)]
struct SyntaxLandmark {
    offset: u32,
    path: String,
    role: &'static str,
    /// Erased-group occurrence when this landmark is a group delimiter.
    erased_group: Option<u32>,
}

fn landmark(offset: u32, path: impl Into<String>, role: &'static str) -> SyntaxLandmark {
    SyntaxLandmark {
        offset,
        path: path.into(),
        role,
        erased_group: None,
    }
}

fn group_landmark(
    offset: u32,
    path: impl Into<String>,
    role: &'static str,
    erased_group: u32,
) -> SyntaxLandmark {
    SyntaxLandmark {
        offset,
        path: path.into(),
        role,
        erased_group: Some(erased_group),
    }
}

/// Group spans that emit/validate would retain under R-M3-9 (exterior or
/// depth-1 interior comment/doc/blank). Used so landmark erased_group ids
/// only number retained shells.
fn retained_group_spans(
    text: &str,
    trivia: &[Trivia],
    tokens: &[crate::token::Token],
    paren_groups: &std::collections::HashSet<(u32, u32)>,
) -> std::collections::HashSet<(u32, u32)> {
    paren_groups
        .iter()
        .copied()
        .filter(|&(s, e)| group_span_is_retained(text, trivia, tokens, s, e))
        .collect()
}

fn group_span_is_retained(
    text: &str,
    trivia: &[Trivia],
    tokens: &[crate::token::Token],
    start: u32,
    end: u32,
) -> bool {
    if end <= start {
        return false;
    }
    if has_immediately_exterior_trivia_free(text, trivia, start, end) {
        return true;
    }
    has_group_owned_interior_trivia_free(trivia, tokens, start, end)
}

fn has_immediately_exterior_trivia_free(
    text: &str,
    trivia: &[Trivia],
    start: u32,
    end: u32,
) -> bool {
    let trail_i = trivia.partition_point(|t| t.span.start < end);
    for t in &trivia[trail_i..] {
        if !matches!(t.kind, TriviaKind::Comment | TriviaKind::DocComment) {
            if t.span.start > end {
                let a = (end as usize).min(text.len());
                let b = (t.span.start as usize).min(text.len());
                if a < b && !gap_is_immediate_exterior(&text[a..b]) {
                    break;
                }
            }
            continue;
        }
        let a = (end as usize).min(text.len());
        let b = (t.span.start as usize).min(text.len());
        if a <= b && gap_is_immediate_exterior(&text[a..b]) {
            return true;
        }
        if t.span.start > end {
            let a = (end as usize).min(text.len());
            let b = (t.span.start as usize).min(text.len());
            if a < b && !gap_is_immediate_exterior(&text[a..b]) {
                break;
            }
        }
    }
    let lead_i = trivia.partition_point(|t| t.span.start < start);
    let mut j = lead_i;
    while j > 0 {
        j -= 1;
        let t = &trivia[j];
        if !matches!(t.kind, TriviaKind::Comment | TriviaKind::DocComment) {
            break;
        }
        if t.span.end > start {
            continue;
        }
        let a = (t.span.end as usize).min(text.len());
        let b = (start as usize).min(text.len());
        if a <= b && gap_is_immediate_exterior(&text[a..b]) {
            if trivia_line_class_free(text, t) == TriviaLineClass::Eol {
                break;
            }
            return true;
        }
        break;
    }
    false
}

fn trivia_line_class_free(text: &str, t: &Trivia) -> TriviaLineClass {
    let start = (t.span.start as usize).min(text.len());
    let bytes = text.as_bytes();
    let mut i = start;
    while i > 0 && (bytes[i - 1] == b' ' || bytes[i - 1] == b'\t') {
        i -= 1;
    }
    if i == 0 {
        return TriviaLineClass::OwnLine;
    }
    match bytes[i - 1] {
        b'\n' | b'\r' => TriviaLineClass::OwnLine,
        _ => TriviaLineClass::Eol,
    }
}

fn has_group_owned_interior_trivia_free(
    trivia: &[Trivia],
    tokens: &[crate::token::Token],
    start: u32,
    end: u32,
) -> bool {
    let interior_end = end.saturating_sub(1);
    if start.saturating_add(1) >= interior_end || trivia.is_empty() {
        return false;
    }
    let i = trivia.partition_point(|t| t.span.start <= start);
    for t in &trivia[i..] {
        if t.span.start >= interior_end {
            break;
        }
        if t.span.start <= start {
            continue;
        }
        if !matches!(
            t.kind,
            TriviaKind::Comment | TriviaKind::DocComment | TriviaKind::BlankLine
        ) {
            continue;
        }
        if delimiter_depth_at_free(tokens, start, t.span.start) == 1 {
            return true;
        }
    }
    false
}

fn delimiter_depth_at_free(tokens: &[crate::token::Token], group_open: u32, pos: u32) -> i32 {
    let start_i = tokens.partition_point(|t| t.span.start < group_open);
    let mut depth = 0i32;
    for t in &tokens[start_i..] {
        if t.span.start >= pos {
            break;
        }
        match t.kind {
            crate::token::TokenKind::LParen
            | crate::token::TokenKind::LBracket
            | crate::token::TokenKind::LBrace => depth += 1,
            crate::token::TokenKind::RParen
            | crate::token::TokenKind::RBracket
            | crate::token::TokenKind::RBrace => depth -= 1,
            _ => {}
        }
    }
    depth
}

fn collect_syntax_landmarks(
    text: &str,
    module: &Module,
    group_index: &GroupIndex,
    retained_groups: &std::collections::HashSet<(u32, u32)>,
) -> Vec<SyntaxLandmark> {
    let mut lm = Vec::new();
    let mut group_counter = 0u32;
    for (i, imp) in module.imports.iter().enumerate() {
        let p = format!("import.{i}");
        lm.push(landmark(imp.span.start, p.clone(), "start"));
        lm.push(landmark(imp.span.end, p.clone(), "end"));
        if let ImportKind::Named(items) = &imp.kind {
            if let Some(open) = find_spelling_offset(text, imp.span.start, imp.path.span.start, "{")
            {
                lm.push(landmark(open, p.clone(), "opener"));
                if let Some(close) =
                    find_spelling_offset(text, open.saturating_add(1), imp.path.span.start, "}")
                {
                    lm.push(landmark(close, p.clone(), "closer"));
                }
            }
            let item_region_start =
                find_spelling_offset(text, imp.span.start, imp.path.span.start, "{")
                    .map(|o| o.saturating_add(1))
                    .unwrap_or(imp.span.start);
            let mut prev_item_end = item_region_start;
            for (j, item) in items.iter().enumerate() {
                let ip = format!("import.{i}.item.{j}");
                match item {
                    ImportItem::Type(n) => {
                        // `type` keyword is a distinct token-role anchor (R-M3-9).
                        if let Some(type_kw) = find_spelling_offset_nearest_before(
                            text,
                            prev_item_end,
                            n.span.start,
                            "type",
                        ) {
                            lm.push(landmark(type_kw, ip.clone(), "type_kw"));
                        }
                        lm.push(landmark(n.span.start, ip.clone(), "start"));
                        lm.push(landmark(n.span.end, ip, "ListElementTerminator"));
                        prev_item_end = n.span.end;
                    }
                    ImportItem::Ctor(n) => {
                        lm.push(landmark(n.span.start, ip.clone(), "start"));
                        lm.push(landmark(n.span.end, ip, "ListElementTerminator"));
                        prev_item_end = n.span.end;
                    }
                }
            }
        }
    }
    for (i, decl) in module.decls.iter().enumerate() {
        collect_decl_landmarks(
            text,
            decl,
            &format!("decl.{i}"),
            &mut lm,
            &mut group_counter,
            &group_index,
            retained_groups,
        );
    }
    lm.sort_by_key(|l| (l.offset, l.role));
    lm
}

fn collect_decl_landmarks(
    text: &str,
    decl: &Decl,
    path: &str,
    lm: &mut Vec<SyntaxLandmark>,
    group_counter: &mut u32,
    group_index: &GroupIndex,
    retained_groups: &std::collections::HashSet<(u32, u32)>,
) {
    let (start, end) = (decl_start(decl), decl_end(decl));
    lm.push(landmark(start, path, "start"));
    lm.push(landmark(end, path, "end"));
    match decl {
        Decl::Extern(e) => {
            for (j, f) in e.fns.iter().enumerate() {
                let fp = format!("{path}.extern.fn.{j}");
                lm.push(landmark(f.span.start, fp.clone(), "start"));
                for (gi, g) in f.generics.iter().enumerate() {
                    let gp = format!("{fp}.generic.{gi}");
                    lm.push(landmark(g.span.start, gp.clone(), "start"));
                    lm.push(landmark(g.span.end, gp, "ListElementTerminator"));
                }
                // Parameter colons are delimiter roles for side-aware trivia.
                for (k, p) in f.params.iter().enumerate() {
                    let pp = format!("{fp}.param.{k}");
                    lm.push(landmark(p.label.span.end, pp.clone(), "colon"));
                    lm.push(landmark(p.span.end, pp, "ListElementTerminator"));
                }
                lm.push(landmark(f.span.end, fp, "end"));
            }
        }
        Decl::TypeAdt(t) => {
            for (j, g) in t.generics.iter().enumerate() {
                let gp = format!("{path}.generic.{j}");
                lm.push(landmark(g.span.start, gp.clone(), "start"));
                lm.push(landmark(g.span.end, gp, "ListElementTerminator"));
            }
            for (j, c) in t.ctors.iter().enumerate() {
                let cp = format!("{path}.ctor.{j}");
                lm.push(landmark(c.span.start, cp.clone(), "start"));
                if let CtorKind::Shape(fields) = &c.kind {
                    for (k, f) in fields.iter().enumerate() {
                        let fp = format!("{cp}.field.{k}");
                        lm.push(landmark(f.name.span.start, fp.clone(), "start"));
                        lm.push(landmark(f.name.span.end, fp.clone(), "colon"));
                        collect_type_landmarks(text, &f.ty, &format!("{fp}.ty"), lm);
                        lm.push(landmark(f.span.end, fp, "ListElementTerminator"));
                    }
                } else if let CtorKind::Payload(ty) = &c.kind {
                    collect_type_landmarks(text, ty, &format!("{cp}.payload"), lm);
                }
                lm.push(landmark(c.span.end, cp, "end"));
            }
        }
        Decl::Let(l) => {
            if let Some(a) = &l.annotation {
                collect_type_landmarks(text, a, &format!("{path}.ann"), lm);
            }
            collect_expr_landmarks(
                text,
                &l.value,
                &format!("{path}.value"),
                lm,
                group_counter,
                group_index,
                retained_groups,
            );
        }
        Decl::Function(f) => {
            for (j, g) in f.generics.iter().enumerate() {
                let gp = format!("{path}.generic.{j}");
                lm.push(landmark(g.span.start, gp.clone(), "start"));
                lm.push(landmark(g.span.end, gp, "ListElementTerminator"));
            }
            if let Some(open) = find_spelling_offset(text, f.name.span.end, f.body.span.start, "(")
            {
                lm.push(landmark(open, format!("{path}.params"), "opener"));
            }
            for (k, p) in f.params.iter().enumerate() {
                let pp = format!("{path}.param.{k}");
                lm.push(landmark(p.label.span.start, pp.clone(), "start"));
                lm.push(landmark(p.label.span.end, pp.clone(), "colon"));
                collect_type_landmarks(text, &p.ty, &format!("{pp}.ty"), lm);
                lm.push(landmark(p.span.end, pp, "ListElementTerminator"));
            }
            if let Some(rt) = &f.return_type {
                collect_type_landmarks(text, rt, &format!("{path}.ret"), lm);
            }
            collect_block_landmarks(
                text,
                &f.body,
                &format!("{path}.body"),
                lm,
                group_counter,
                group_index,
                retained_groups,
            );
        }
        Decl::Test(t) => collect_block_landmarks(
            text,
            &t.body,
            &format!("{path}.body"),
            lm,
            group_counter,
            group_index,
            retained_groups,
        ),
        Decl::TypeAbstract(t) => {
            for (j, g) in t.generics.iter().enumerate() {
                let gp = format!("{path}.generic.{j}");
                lm.push(landmark(g.span.start, gp.clone(), "start"));
                lm.push(landmark(g.span.end, gp, "ListElementTerminator"));
            }
            collect_type_landmarks(text, &t.underlying, &format!("{path}.underlying"), lm);
        }
        Decl::TypeSubset(t) => {
            collect_type_landmarks(text, &t.parent, &format!("{path}.parent"), lm);
        }
    }
}

fn collect_type_landmarks(text: &str, t: &TypeExpr, path: &str, lm: &mut Vec<SyntaxLandmark>) {
    lm.push(landmark(t.span.start, path, "start"));
    match &t.kind {
        TypeExprKind::Named { args, .. } => {
            for (i, a) in args.iter().enumerate() {
                collect_type_landmarks(text, a, &format!("{path}.targ.{i}"), lm);
            }
        }
        TypeExprKind::Void => {}
        TypeExprKind::Record(fields) => {
            if let Some(open) = find_spelling_offset(text, t.span.start, t.span.end, "{") {
                lm.push(landmark(open, path, "opener"));
            }
            for (i, f) in fields.iter().enumerate() {
                let fp = format!("{path}.field.{i}");
                lm.push(landmark(f.name.span.start, fp.clone(), "start"));
                lm.push(landmark(f.name.span.end, fp.clone(), "colon"));
                collect_type_landmarks(text, &f.ty, &format!("{fp}.ty"), lm);
                lm.push(landmark(f.span.end, fp, "ListElementTerminator"));
            }
            lm.push(landmark(t.span.end.saturating_sub(1), path, "closer"));
        }
        TypeExprKind::Function { params, ret } => {
            for (i, p) in params.iter().enumerate() {
                collect_type_landmarks(text, p, &format!("{path}.param.{i}"), lm);
            }
            collect_type_landmarks(text, ret, &format!("{path}.ret"), lm);
        }
    }
    lm.push(landmark(t.span.end, path, "end"));
}

fn collect_let_lhs_landmarks(lhs: &LetLhs, path: &str, lm: &mut Vec<SyntaxLandmark>) {
    match lhs {
        LetLhs::Name(_) => {}
        LetLhs::Record(r) => {
            for (i, f) in r.fields.iter().enumerate() {
                let fp = format!("{path}.field.{i}");
                match f {
                    RecordFieldPattern::Pun(n) => {
                        lm.push(landmark(n.span.end, fp, "ListElementTerminator"));
                    }
                    RecordFieldPattern::Named { name, pattern } => {
                        lm.push(landmark(name.span.end, fp.clone(), "colon"));
                        lm.push(landmark(pattern.span.end, fp, "ListElementTerminator"));
                    }
                }
            }
        }
        LetLhs::Ctor(c) => {
            for (i, a) in c.args.iter().enumerate() {
                let ap = format!("{path}.arg.{i}");
                match a {
                    CtorPatternArg::Named { name, pattern } => {
                        lm.push(landmark(name.span.end, ap.clone(), "colon"));
                        lm.push(landmark(pattern.span.end, ap, "ListElementTerminator"));
                    }
                    CtorPatternArg::Bare(p) => {
                        lm.push(landmark(p.span.end, ap, "ListElementTerminator"));
                    }
                }
            }
        }
    }
}

fn collect_block_landmarks(
    text: &str,
    block: &Block,
    path: &str,
    lm: &mut Vec<SyntaxLandmark>,
    group_counter: &mut u32,
    group_index: &GroupIndex,
    retained_groups: &std::collections::HashSet<(u32, u32)>,
) {
    lm.push(landmark(block.span.start, path, "opener"));
    lm.push(landmark(block.span.start, path, "start"));
    for (i, item) in block.items.iter().enumerate() {
        let ip = format!("{path}.item.{i}");
        match item {
            BlockItem::Let(l) => {
                lm.push(landmark(l.span.start, ip.clone(), "start"));
                collect_let_lhs_landmarks(&l.lhs, &format!("{ip}.lhs"), lm);
                collect_expr_landmarks(
                    text,
                    &l.value,
                    &format!("{ip}.value"),
                    lm,
                    group_counter,
                    group_index,
                    retained_groups,
                );
                lm.push(landmark(l.span.end, ip, "end"));
            }
            BlockItem::Expr(e) => {
                lm.push(landmark(e.span.start, ip.clone(), "start"));
                collect_expr_landmarks(
                    text,
                    e,
                    &ip,
                    lm,
                    group_counter,
                    group_index,
                    retained_groups,
                );
                lm.push(landmark(e.span.end, ip, "end"));
            }
        }
    }
    lm.push(landmark(block.span.end, path, "closer"));
    lm.push(landmark(block.span.end, path, "end"));
}

fn collect_if_landmarks(
    text: &str,
    i: &ast::IfExpr,
    path: &str,
    lm: &mut Vec<SyntaxLandmark>,
    group_counter: &mut u32,
    group_index: &GroupIndex,
    retained_groups: &std::collections::HashSet<(u32, u32)>,
) {
    collect_expr_landmarks(
        text,
        &i.cond,
        &format!("{path}.cond"),
        lm,
        group_counter,
        group_index,
        retained_groups,
    );
    collect_block_landmarks(
        text,
        &i.then,
        &format!("{path}.then"),
        lm,
        group_counter,
        group_index,
        retained_groups,
    );
    if let Some(e) = &i.else_ {
        match e {
            ElseBranch::Block(b) => collect_block_landmarks(
                text,
                b,
                &format!("{path}.else"),
                lm,
                group_counter,
                group_index,
                retained_groups,
            ),
            ElseBranch::If(inner) => collect_if_landmarks(
                text,
                inner,
                &format!("{path}.elseif"),
                lm,
                group_counter,
                group_index,
                retained_groups,
            ),
        }
    }
}

/// Groups owned by this expression node: recorded paren spans inside
/// `expr.span` that are not wholly contained in any direct child expression
/// span. Outer-first. Child-owned groups such as `(2)` inside `(1 + (2))`
/// are excluded; independent nested pairs on the same leaf such as
/// `((1)\n// c\n)` are retained (R-M3-9 one owner per occurrence).
///
/// Uses the interval ownership index so shallow sibling scans are near-linear
/// rather than full-set-per-node (R-M3-9 / PLAN.md).
fn expr_owned_group_layers(expr: &Expr, group_index: &GroupIndex) -> Vec<(u32, u32)> {
    group_index.owned_layers(
        expr.span.start,
        expr.span.end,
        &direct_child_expr_spans(expr),
    )
}

/// Spans of direct child expressions (not transitive).
fn direct_child_expr_spans(expr: &Expr) -> Vec<(u32, u32)> {
    let mut out = Vec::new();
    let mut push = |e: &Expr| out.push((e.span.start, e.span.end));
    match &expr.kind {
        ExprKind::Binary { lhs, rhs, .. } => {
            push(lhs);
            push(rhs);
        }
        ExprKind::Pipe { subject, stage, .. } => {
            push(subject);
            push(stage);
        }
        ExprKind::Ternary {
            cond,
            then_branch,
            else_branch,
        } => {
            push(cond);
            push(then_branch);
            push(else_branch);
        }
        ExprKind::Unary { operand, .. }
        | ExprKind::Propagate(operand)
        | ExprKind::Await(operand)
        | ExprKind::Return(operand)
        | ExprKind::Produce(operand)
        | ExprKind::Panic(operand)
        | ExprKind::Inspect(operand) => push(operand),
        ExprKind::Call { callee, args } => {
            push(callee);
            for a in args {
                match a {
                    Arg::Labeled { value, .. } | Arg::Bare(value) | Arg::Spread(value) => {
                        push(value)
                    }
                }
            }
        }
        ExprKind::Field { base, .. } | ExprKind::OptField { base, .. } => push(base),
        ExprKind::Index { base, index } => {
            push(base);
            push(index);
        }
        ExprKind::List(els) => {
            for e in els {
                push(e);
            }
        }
        ExprKind::Record(items) => {
            for it in items {
                match it {
                    RecordItem::Field { value, .. } | RecordItem::Spread(value) => push(value),
                }
            }
        }
        ExprKind::DictLit(entries) => {
            for e in entries {
                push(&e.key);
                push(&e.value);
            }
        }
        ExprKind::Lambda { body, .. } => push(body),
        ExprKind::Match {
            scrutinee, arms, ..
        } => {
            push(scrutinee);
            for arm in arms {
                if let Some(g) = &arm.guard {
                    push(g);
                }
                push(&arm.body);
            }
        }
        ExprKind::If(i) => {
            push(&i.cond);
            // then/else are blocks, not bare exprs at this level
        }
        ExprKind::Block(_)
        | ExprKind::Template(_)
        | ExprKind::Int(_)
        | ExprKind::Float(_)
        | ExprKind::Str(_)
        | ExprKind::Bool(_)
        | ExprKind::Void
        | ExprKind::Var(_)
        | ExprKind::CtorName(_) => {}
    }
    out
}

/// Pattern landmarks for rest/constructor prefix punctuation (R-M3-5/9).
fn collect_pattern_landmarks(text: &str, p: &Pattern, path: &str, lm: &mut Vec<SyntaxLandmark>) {
    lm.push(landmark(p.span.start, path, "start"));
    match &p.kind {
        PatternKind::List(l) => {
            lm.push(landmark(p.span.start, path, "opener"));
            for (i, e) in l.elements.iter().enumerate() {
                collect_pattern_landmarks(text, e, &format!("{path}.elem.{i}"), lm);
                lm.push(landmark(
                    e.span.end,
                    format!("{path}.elem.{i}"),
                    "ListElementTerminator",
                ));
            }
            if let Some(rest) = &l.rest {
                let bind_start = match rest {
                    ListRest::Binding(n) => n.span.start,
                    ListRest::Wildcard(s) => s.start,
                };
                let region = if let Some(last) = l.elements.last() {
                    last.span.end
                } else {
                    p.span.start.saturating_add(1)
                };
                if let Some(ell) =
                    find_spelling_offset_nearest_before(text, region, bind_start, "...")
                {
                    lm.push(landmark(ell, format!("{path}.rest"), "ellipsis"));
                    lm.push(landmark(ell + 3, format!("{path}.rest"), "after_ellipsis"));
                }
                lm.push(landmark(bind_start, format!("{path}.rest"), "start"));
            }
            lm.push(landmark(p.span.end.saturating_sub(1), path, "closer"));
        }
        PatternKind::Ctor(c) => {
            lm.push(landmark(c.ctor.span.start, path, "ctor"));
            lm.push(landmark(c.ctor.span.end, path, "after_ctor"));
            if !c.args.is_empty() {
                if let Some(paren) = find_spelling_offset(text, c.ctor.span.end, c.span.end, "(") {
                    lm.push(landmark(paren, path, "opener"));
                }
                for (i, a) in c.args.iter().enumerate() {
                    match a {
                        CtorPatternArg::Named { name, pattern } => {
                            collect_pattern_landmarks(
                                text,
                                pattern,
                                &format!("{path}.arg.{i}"),
                                lm,
                            );
                            lm.push(landmark(
                                pattern.span.end,
                                format!("{path}.arg.{i}"),
                                "ListElementTerminator",
                            ));
                            let _ = name;
                        }
                        CtorPatternArg::Bare(pat) => {
                            collect_pattern_landmarks(text, pat, &format!("{path}.arg.{i}"), lm);
                            lm.push(landmark(
                                pat.span.end,
                                format!("{path}.arg.{i}"),
                                "ListElementTerminator",
                            ));
                        }
                    }
                }
            }
        }
        PatternKind::Record(r) => {
            for (i, f) in r.fields.iter().enumerate() {
                match f {
                    RecordFieldPattern::Pun(n) => {
                        lm.push(landmark(n.span.start, format!("{path}.field.{i}"), "start"));
                    }
                    RecordFieldPattern::Named { name, pattern } => {
                        lm.push(landmark(
                            name.span.start,
                            format!("{path}.field.{i}"),
                            "start",
                        ));
                        collect_pattern_landmarks(
                            text,
                            pattern,
                            &format!("{path}.field.{i}.pat"),
                            lm,
                        );
                    }
                }
            }
        }
        PatternKind::As { inner, name } => {
            collect_pattern_landmarks(text, inner, &format!("{path}.inner"), lm);
            lm.push(landmark(name.span.start, path, "as_name"));
        }
        PatternKind::Or(alts) => {
            for (i, a) in alts.iter().enumerate() {
                collect_pattern_landmarks(text, a, &format!("{path}.alt.{i}"), lm);
            }
        }
        _ => {}
    }
    lm.push(landmark(p.span.end, path, "end"));
}

fn collect_expr_landmarks(
    text: &str,
    expr: &Expr,
    path: &str,
    lm: &mut Vec<SyntaxLandmark>,
    group_counter: &mut u32,
    group_index: &GroupIndex,
    retained_groups: &std::collections::HashSet<(u32, u32)>,
) {
    // Path-local layers: this expression's owned groups only (not children).
    // Only **retained** shells get landmarks / erased_group ids so peeling an
    // unretained outer or inner layer cannot renumber a named boundary (R-M3-9).
    // Outer-first among retained layers: 0 is the outermost retained shell.
    let layers: Vec<(u32, u32)> = expr_owned_group_layers(expr, group_index)
        .into_iter()
        .filter(|span| retained_groups.contains(span))
        .collect();
    let n_layers = layers.len() as u32;
    for (gid, &(s, e)) in layers.iter().enumerate() {
        let gid = gid as u32;
        lm.push(group_landmark(s, path, "opener", gid));
        lm.push(group_landmark(
            e.saturating_sub(1).max(s),
            path,
            "closer",
            gid,
        ));
    }
    // Start/end use outermost retained shell (gid 0) when present.
    if n_layers > 0 {
        lm.push(group_landmark(expr.span.start, path, "start", 0));
    } else {
        lm.push(landmark(expr.span.start, path, "start"));
    }
    match &expr.kind {
        ExprKind::Call { callee, args } => {
            collect_expr_landmarks(
                text,
                callee,
                &format!("{path}.callee"),
                lm,
                group_counter,
                group_index,
                retained_groups,
            );
            // Actual `(` token is the opener for EOL ownership (R-M3-5).
            // Erased outer groups widen `expr.span`; locate the real call
            // closer after the last argument (R-M3-5/9).
            let paren = find_spelling_offset(text, callee.span.end, expr.span.end, "(")
                .unwrap_or(callee.span.end);
            lm.push(landmark(paren, path, "opener"));
            let mut prev_end = paren.saturating_add(1);
            for (i, a) in args.iter().enumerate() {
                let ap = format!("{path}.arg.{i}");
                match a {
                    Arg::Labeled { label, value } => {
                        lm.push(landmark(label.span.start, ap.clone(), "label"));
                        lm.push(landmark(label.span.end, ap.clone(), "colon"));
                        collect_expr_landmarks(
                            text,
                            value,
                            &format!("{ap}.value"),
                            lm,
                            group_counter,
                            group_index,
                            retained_groups,
                        );
                        lm.push(landmark(value.span.end, ap, "ListElementTerminator"));
                        prev_end = value.span.end;
                    }
                    Arg::Bare(v) => {
                        collect_expr_landmarks(
                            text,
                            v,
                            &ap,
                            lm,
                            group_counter,
                            group_index,
                            retained_groups,
                        );
                        lm.push(landmark(v.span.end, ap, "ListElementTerminator"));
                        prev_end = v.span.end;
                    }
                    Arg::Spread(v) => {
                        // Spread prefix is a distinct token role (R-M3-5); do
                        // not conflate with Bare for trivia anchors.
                        if let Some(off) =
                            find_spelling_offset_nearest_before(text, prev_end, v.span.start, "..")
                        {
                            lm.push(landmark(off, ap.clone(), "spread"));
                        }
                        collect_expr_landmarks(
                            text,
                            v,
                            &format!("{ap}.operand"),
                            lm,
                            group_counter,
                            group_index,
                            retained_groups,
                        );
                        lm.push(landmark(v.span.end, ap, "ListElementTerminator"));
                        prev_end = v.span.end;
                    }
                }
            }
            let close = find_spelling_offset(text, prev_end, expr.span.end, ")")
                .unwrap_or(expr.span.end.saturating_sub(1).max(paren));
            lm.push(landmark(close, path, "closer"));
        }
        ExprKind::List(els) => {
            // Erased outer groups widen `expr.span` through parentheses; use
            // real bracket positions so comments after `]` do not attach as
            // list pre-closer trivia (R-M3-9).
            let open = find_spelling_offset(text, expr.span.start, expr.span.end, "[")
                .unwrap_or(expr.span.start);
            let close = find_spelling_offset_nearest_before(
                text,
                open.saturating_add(1),
                expr.span.end,
                "]",
            )
            .unwrap_or(expr.span.end.saturating_sub(1).max(open));
            lm.push(landmark(open, path, "opener"));
            for (i, e) in els.iter().enumerate() {
                collect_expr_landmarks(
                    text,
                    e,
                    &format!("{path}.elem.{i}"),
                    lm,
                    group_counter,
                    group_index,
                    retained_groups,
                );
                lm.push(landmark(
                    e.span.end,
                    format!("{path}.elem.{i}"),
                    "ListElementTerminator",
                ));
            }
            lm.push(landmark(close, path, "closer"));
        }
        ExprKind::Record(items) => {
            // Erased outer groups widen `expr.span` through parentheses; use
            // real brace positions so comments after `}` do not attach as
            // record pre-closer trivia (R-M3-9).
            let open = find_spelling_offset(text, expr.span.start, expr.span.end, "{")
                .unwrap_or(expr.span.start);
            lm.push(landmark(open, path, "opener"));
            let mut prev_end = open.saturating_add(1);
            for (i, item) in items.iter().enumerate() {
                let ip = format!("{path}.field.{i}");
                match item {
                    RecordItem::Field { name, value } => {
                        lm.push(landmark(name.span.start, ip.clone(), "label"));
                        lm.push(landmark(name.span.end, ip.clone(), "colon"));
                        collect_expr_landmarks(
                            text,
                            value,
                            &format!("{ip}.value"),
                            lm,
                            group_counter,
                            group_index,
                            retained_groups,
                        );
                        lm.push(landmark(value.span.end, ip, "ListElementTerminator"));
                        prev_end = value.span.end;
                    }
                    RecordItem::Spread(v) => {
                        collect_expr_landmarks(
                            text,
                            v,
                            &ip,
                            lm,
                            group_counter,
                            group_index,
                            retained_groups,
                        );
                        lm.push(landmark(v.span.end, ip, "ListElementTerminator"));
                        prev_end = v.span.end;
                    }
                }
            }
            let close = find_spelling_offset(text, prev_end, expr.span.end, "}")
                .unwrap_or(expr.span.end.saturating_sub(1).max(open));
            lm.push(landmark(close, path, "closer"));
        }
        ExprKind::DictLit(entries) => {
            let open = find_spelling_offset(text, expr.span.start, expr.span.end, "{")
                .unwrap_or(expr.span.start);
            lm.push(landmark(open, path, "opener"));
            let mut prev_end = open.saturating_add(1);
            for (i, e) in entries.iter().enumerate() {
                let ip = format!("{path}.entry.{i}");
                collect_expr_landmarks(
                    text,
                    &e.key,
                    &format!("{ip}.key"),
                    lm,
                    group_counter,
                    group_index,
                    retained_groups,
                );
                lm.push(landmark(e.key.span.end, ip.clone(), "colon"));
                collect_expr_landmarks(
                    text,
                    &e.value,
                    &format!("{ip}.value"),
                    lm,
                    group_counter,
                    group_index,
                    retained_groups,
                );
                lm.push(landmark(e.value.span.end, ip, "ListElementTerminator"));
                prev_end = e.value.span.end;
            }
            let close = find_spelling_offset(text, prev_end, expr.span.end, "}")
                .unwrap_or(expr.span.end.saturating_sub(1).max(open));
            lm.push(landmark(close, path, "closer"));
        }
        ExprKind::Match {
            scrutinee, arms, ..
        } => {
            collect_expr_landmarks(
                text,
                scrutinee,
                &format!("{path}.scrutinee"),
                lm,
                group_counter,
                group_index,
                retained_groups,
            );
            // Provenance-matched brace opener/closer so trailing trivia after
            // `}` cannot attach as match pre-closer under outer groups (R-M3-5/9).
            let brace_open = find_spelling_offset(text, scrutinee.span.end, expr.span.end, "{")
                .unwrap_or(scrutinee.span.end);
            lm.push(landmark(brace_open, path, "opener"));
            let mut prev_end = brace_open.saturating_add(1);
            for (i, arm) in arms.iter().enumerate() {
                let ap = format!("{path}.arm.{i}");
                lm.push(landmark(arm.pattern.span.start, ap.clone(), "start"));
                collect_pattern_landmarks(text, &arm.pattern, &format!("{ap}.pattern"), lm);
                let left_end = if let Some(g) = &arm.guard {
                    if let Some(if_kw) =
                        find_spelling_offset(text, arm.pattern.span.end, g.span.start, "if")
                    {
                        lm.push(landmark(if_kw, ap.clone(), "guard_if"));
                        lm.push(landmark(if_kw + 2, format!("{ap}.guard"), "before"));
                    }
                    collect_expr_landmarks(
                        text,
                        g,
                        &format!("{ap}.guard"),
                        lm,
                        group_counter,
                        group_index,
                        retained_groups,
                    );
                    g.span.end
                } else {
                    arm.pattern.span.end
                };
                // End of `=>` anchors arrow-right EOL trivia (R-M3-5).
                if let Some(arrow) = find_spelling_offset(text, left_end, arm.body.span.start, "=>")
                {
                    lm.push(landmark(arrow + 2, ap.clone(), "ListElementTerminator"));
                }
                collect_expr_landmarks(
                    text,
                    &arm.body,
                    &format!("{ap}.body"),
                    lm,
                    group_counter,
                    group_index,
                    retained_groups,
                );
                lm.push(landmark(arm.span.end, ap, "end"));
                prev_end = arm.span.end;
            }
            let brace_close = find_spelling_offset(text, prev_end, expr.span.end, "}")
                .unwrap_or(expr.span.end.saturating_sub(1).max(brace_open));
            lm.push(landmark(brace_close, path, "closer"));
        }
        ExprKind::Pipe { op, subject, stage } => {
            collect_expr_landmarks(
                text,
                subject,
                &format!("{path}.pipe.subject"),
                lm,
                group_counter,
                group_index,
                retained_groups,
            );
            // Side-aware pipe operator landmark (R-M3-5): end of `|>` / `|?>`
            // so left-of-op and right-of-op trivia cannot share one anchor.
            let spelling = operator::pipe_spelling(*op);
            if let Some(off) =
                find_spelling_offset(text, subject.span.end, stage.span.start, spelling)
            {
                lm.push(landmark(
                    off.saturating_add(spelling.len() as u32),
                    path,
                    "op",
                ));
            }
            collect_expr_landmarks(
                text,
                stage,
                &format!("{path}.pipe.stage"),
                lm,
                group_counter,
                group_index,
                retained_groups,
            );
        }
        ExprKind::Binary { op, lhs, rhs } => {
            collect_expr_landmarks(
                text,
                lhs,
                &format!("{path}.lhs"),
                lm,
                group_counter,
                group_index,
                retained_groups,
            );
            // Side-aware binary operator landmark (R-M3-5): end of the operator
            // token distinguishes `lhs\n//c\n+ rhs` from `lhs +\n//c\nrhs`.
            let spelling = operator::binary_spelling(*op);
            if let Some(off) = find_spelling_offset(text, lhs.span.end, rhs.span.start, spelling) {
                lm.push(landmark(
                    off.saturating_add(spelling.len() as u32),
                    path,
                    "op",
                ));
            }
            collect_expr_landmarks(
                text,
                rhs,
                &format!("{path}.rhs"),
                lm,
                group_counter,
                group_index,
                retained_groups,
            );
        }
        ExprKind::Ternary {
            cond,
            then_branch,
            else_branch,
        } => {
            collect_expr_landmarks(
                text,
                cond,
                &format!("{path}.cond"),
                lm,
                group_counter,
                group_index,
                retained_groups,
            );
            collect_expr_landmarks(
                text,
                then_branch,
                &format!("{path}.then"),
                lm,
                group_counter,
                group_index,
                retained_groups,
            );
            collect_expr_landmarks(
                text,
                else_branch,
                &format!("{path}.else"),
                lm,
                group_counter,
                group_index,
                retained_groups,
            );
        }
        ExprKind::Lambda { body, params, .. } => {
            for (i, p) in params.iter().enumerate() {
                let pp = format!("{path}.param.{i}");
                if p.annotation.is_some() {
                    lm.push(landmark(p.name.span.end, pp.clone(), "colon"));
                }
                lm.push(landmark(p.span.end, pp, "ListElementTerminator"));
            }
            collect_expr_landmarks(
                text,
                body,
                &format!("{path}.body"),
                lm,
                group_counter,
                group_index,
                retained_groups,
            );
        }
        ExprKind::Block(b) => collect_block_landmarks(
            text,
            b,
            &format!("{path}.block"),
            lm,
            group_counter,
            group_index,
            retained_groups,
        ),
        ExprKind::If(i) => {
            collect_if_landmarks(
                text,
                i,
                path,
                lm,
                group_counter,
                group_index,
                retained_groups,
            );
        }
        ExprKind::Unary { operand, .. }
        | ExprKind::Propagate(operand)
        | ExprKind::Await(operand)
        | ExprKind::Return(operand)
        | ExprKind::Produce(operand)
        | ExprKind::Panic(operand)
        | ExprKind::Inspect(operand) => {
            collect_expr_landmarks(
                text,
                operand,
                &format!("{path}.inner"),
                lm,
                group_counter,
                group_index,
                retained_groups,
            );
        }
        ExprKind::Field { base, name } => {
            collect_expr_landmarks(
                text,
                base,
                &format!("{path}.base"),
                lm,
                group_counter,
                group_index,
                retained_groups,
            );
            // End of `.` anchors operator-right EOL trivia (R-M3-5).
            if let Some(dot) = find_spelling_offset(text, base.span.end, name.span.start, ".") {
                lm.push(landmark(dot + 1, path, "ListElementTerminator"));
            }
        }
        ExprKind::OptField { base, name } => {
            collect_expr_landmarks(
                text,
                base,
                &format!("{path}.base"),
                lm,
                group_counter,
                group_index,
                retained_groups,
            );
            if let Some(dot) = find_spelling_offset(text, base.span.end, name.span.start, "?.") {
                lm.push(landmark(dot + 2, path, "ListElementTerminator"));
            }
        }
        ExprKind::Index { base, index } => {
            collect_expr_landmarks(
                text,
                base,
                &format!("{path}.base"),
                lm,
                group_counter,
                group_index,
                retained_groups,
            );
            collect_expr_landmarks(
                text,
                index,
                &format!("{path}.index"),
                lm,
                group_counter,
                group_index,
                retained_groups,
            );
        }
        ExprKind::Template(t) => {
            for (i, (hole, _)) in t.rest.iter().enumerate() {
                collect_expr_landmarks(
                    text,
                    hole,
                    &format!("{path}.hole.{i}"),
                    lm,
                    group_counter,
                    group_index,
                    retained_groups,
                );
            }
        }
        ExprKind::Int(_)
        | ExprKind::Float(_)
        | ExprKind::Str(_)
        | ExprKind::Bool(_)
        | ExprKind::Void
        | ExprKind::Var(_)
        | ExprKind::CtorName(_) => {}
    }
    if n_layers > 0 {
        lm.push(group_landmark(expr.span.end, path, "end", 0));
    } else {
        lm.push(landmark(expr.span.end, path, "end"));
    }
}

/// Indexed/monotone anchor assignment: `eol_i` / `start_i` only advance.
/// Total over a source-ordered trivia stream is O(T + L).
fn anchor_for_trivia_indexed(
    text: &str,
    t: &Trivia,
    landmarks: &[SyntaxLandmark],
    eol_i: &mut usize,
    start_i: &mut usize,
) -> (SyntaxAnchor, TriviaLineClass) {
    let start = t.span.start;

    // Advance eol cursor to the last landmark at or before `start`.
    while *eol_i + 1 < landmarks.len() && landmarks[*eol_i + 1].offset <= start {
        *eol_i += 1;
    }
    // Scan backward from eol_i for an EOL-owning landmark. The window is
    // short in practice (one construct), and the cursor never rewinds past
    // previous trivia starts in a way that re-scans the whole array: we only
    // walk landmarks between the previous cursor and start (amortized O(1)
    // per trivia across the stream). Cap the backward walk to landmarks at
    // this offset band.
    let mut best_eol: Option<&SyntaxLandmark> = None;
    if !landmarks.is_empty() {
        let mut j = (*eol_i).min(landmarks.len().saturating_sub(1));
        loop {
            let lm = &landmarks[j];
            if lm.offset > start {
                if j == 0 {
                    break;
                }
                j -= 1;
                continue;
            }
            if matches!(
                lm.role,
                "end" | "ListElementTerminator" | "colon" | "closer" | "opener" | "op"
            ) {
                if only_eol_gap_text(text, lm.offset, start) {
                    best_eol = Some(lm);
                    break;
                }
            }
            if lm.offset < start && lm.role == "start" {
                break;
            }
            if j == 0 {
                break;
            }
            j -= 1;
        }
    }
    if let Some(lm) = best_eol {
        let role = match lm.role {
            "ListElementTerminator" => "ListElementTerminator",
            "colon" => "colon",
            "op" => "op",
            "closer" | "opener" => lm.role,
            _ => "eol",
        };
        return (
            SyntaxAnchor {
                path: lm.path.clone(),
                role,
                erased_group: lm.erased_group,
            },
            TriviaLineClass::Eol,
        );
    }

    // Leading / own-line: advance past landmarks strictly before the trivia,
    // then take the next start or side-aware delimiter (colon/op/opener/closer).
    // Do not skip delimiter roles that sit between the trivia and the next
    // construct start — that would make left-of-op and right-of-op comments
    // share one rhs/before anchor (R-M3-5).
    while *start_i < landmarks.len() && landmarks[*start_i].offset < start {
        *start_i += 1;
    }
    let mut k = *start_i;
    while k < landmarks.len() {
        let lm = &landmarks[k];
        if lm.offset >= start && matches!(lm.role, "start" | "opener" | "colon" | "closer" | "op") {
            *start_i = k;
            return (
                SyntaxAnchor {
                    path: lm.path.clone(),
                    role: if lm.role == "start" {
                        "before"
                    } else {
                        lm.role
                    },
                    erased_group: lm.erased_group,
                },
                TriviaLineClass::OwnLine,
            );
        }
        k += 1;
    }
    // Trailing free-floating (after last construct). Do not inherit an
    // erased-group occurrence from the last landmark: free-floating trivia is
    // not boundary-named by that group, and a redundant outer group must not
    // change the stable after-anchor when peeled (R-M3-9).
    let last = landmarks.last();
    (
        SyntaxAnchor {
            path: last
                .map(|l| l.path.clone())
                .unwrap_or_else(|| "module".into()),
            role: "after",
            erased_group: None,
        },
        TriviaLineClass::OwnLine,
    )
}

fn only_eol_gap_text(text: &str, from: u32, to: u32) -> bool {
    let a = (from as usize).min(text.len());
    let b = (to as usize).min(text.len());
    if a > b {
        return false;
    }
    // Horizontal WS, at most one optional trailing comma (list terminator
    // transparency), and at most one colon when the landmark is the label
    // end rather than the colon token itself (R-M3-5 / R-M3-9).
    let mut seen_comma = false;
    let mut seen_colon = false;
    for c in text[a..b].chars() {
        match c {
            ' ' | '\t' => {}
            ',' if !seen_comma => seen_comma = true,
            ':' if !seen_colon => seen_colon = true,
            _ => return false,
        }
    }
    true
}

fn collect_decl_docs(module: &Module) -> Vec<Vec<String>> {
    module
        .decls
        .iter()
        .map(|d| {
            let docs = match d {
                Decl::Function(f) => &f.doc,
                Decl::TypeAdt(t) => &t.doc,
                Decl::TypeAbstract(t) => &t.doc,
                Decl::TypeSubset(t) => &t.doc,
                Decl::Let(l) => &l.doc,
                Decl::Extern(e) => &e.doc,
                Decl::Test(t) => &t.doc,
            };
            docs.iter().map(|d| d.text.clone()).collect()
        })
        .collect()
}

// ─────────────────────────── warnings ───────────────────────────

fn collect_warnings(file: &SourceFile, module: &Module) -> Result<Vec<FormatWarning>, FormatError> {
    let mut sites: Vec<(u32, FormatWarningKind)> = Vec::new();
    let tokens = lex_tokens_for_carriers(file.text())?;

    for decl in &module.decls {
        if let Decl::Function(f) = decl {
            if f.export && f.return_type.is_none() {
                sites.push((
                    f.name.span.start,
                    FormatWarningKind::ExportedFunctionMissingReturnAnnotation {
                        name: f.name.name.clone(),
                    },
                ));
            }
            walk_block_warnings(&f.body, &mut sites, WarningExprRoot::Other, &tokens);
        }
        match decl {
            Decl::Let(l) => walk_expr_warnings(
                &l.value,
                &mut sites,
                WarningExprRoot::LetInitializer,
                &tokens,
            ),
            Decl::Test(t) => {
                walk_block_warnings(&t.body, &mut sites, WarningExprRoot::Other, &tokens)
            }
            Decl::Function(_) | Decl::TypeAdt(_) | Decl::TypeAbstract(_) | Decl::TypeSubset(_) | Decl::Extern(_) => {}
        }
    }

    sites.sort_by(|a, b| {
        a.0.cmp(&b.0)
            .then_with(|| warning_kind_ord(&a.1).cmp(&warning_kind_ord(&b.1)))
    });

    // Resolve all sorted sites in one monotone source pass (R-M3-10): O(N + L)
    // rather than O(N · line_len) repeated prefix scans.
    let coords = file
        .line_cols_sorted(sites.iter().map(|(o, _)| *o))
        .map_err(|e| match e {
            SourcePositionError::BeyondEnd { offset, source_len } => FormatError::new(format!(
                "warning offset {offset} beyond source length {source_len}"
            )),
            SourcePositionError::NotUtf8Boundary { offset } => {
                FormatError::new(format!("warning offset {offset} is not a UTF-8 boundary"))
            }
            SourcePositionError::UnsortedOffset { previous, offset } => FormatError::new(format!(
                "warning offsets not sorted: {offset} follows {previous}"
            )),
        })?;
    let mut warnings = Vec::with_capacity(sites.len());
    for ((offset, kind), (line, column)) in sites.into_iter().zip(coords) {
        warnings.push(FormatWarning {
            location: InputSourceLocation {
                line,
                column,
                offset,
            },
            kind,
        });
    }
    Ok(warnings)
}

fn warning_kind_ord(k: &FormatWarningKind) -> u8 {
    match k {
        FormatWarningKind::ExportedFunctionMissingReturnAnnotation { .. } => 0,
        FormatWarningKind::PropagationDoesNotTerminateBinding => 1,
    }
}

#[derive(Clone, Copy)]
enum WarningExprRoot {
    LetInitializer,
    Other,
}

fn walk_block_warnings(
    block: &Block,
    sites: &mut Vec<(u32, FormatWarningKind)>,
    root: WarningExprRoot,
    tokens: &[crate::token::Token],
) {
    for item in &block.items {
        match item {
            BlockItem::Let(l) => {
                walk_expr_warnings(&l.value, sites, WarningExprRoot::LetInitializer, tokens);
            }
            BlockItem::Expr(e) => walk_expr_warnings(e, sites, root, tokens),
        }
    }
}

fn walk_expr_warnings(
    expr: &Expr,
    sites: &mut Vec<(u32, FormatWarningKind)>,
    root: WarningExprRoot,
    tokens: &[crate::token::Token],
) {
    let _root = root;
    match &expr.kind {
        ExprKind::Propagate(inner) => {
            // R-TRY: prefix `try` is valid as a statement (void gates) and as a
            // let initializer — no "must terminate binding" warning.
            walk_expr_warnings(inner, sites, WarningExprRoot::Other, tokens);
        }
        ExprKind::Field { base, .. }
        | ExprKind::OptField { base, .. }
        | ExprKind::Unary { operand: base, .. }
        | ExprKind::Await(base)
        | ExprKind::Return(base)
        | ExprKind::Produce(base)
        | ExprKind::Panic(base)
        | ExprKind::Inspect(base) => {
            walk_expr_warnings(base, sites, WarningExprRoot::Other, tokens)
        }
        ExprKind::Index { base, index } => {
            walk_expr_warnings(base, sites, WarningExprRoot::Other, tokens);
            walk_expr_warnings(index, sites, WarningExprRoot::Other, tokens);
        }
        ExprKind::DictLit(entries) => {
            for e in entries {
                walk_expr_warnings(&e.key, sites, WarningExprRoot::Other, tokens);
                walk_expr_warnings(&e.value, sites, WarningExprRoot::Other, tokens);
            }
        }
        ExprKind::Binary { lhs, rhs, .. }
        | ExprKind::Pipe {
            subject: lhs,
            stage: rhs,
            ..
        } => {
            walk_expr_warnings(lhs, sites, WarningExprRoot::Other, tokens);
            walk_expr_warnings(rhs, sites, WarningExprRoot::Other, tokens);
        }
        ExprKind::Ternary {
            cond,
            then_branch,
            else_branch,
        } => {
            walk_expr_warnings(cond, sites, WarningExprRoot::Other, tokens);
            walk_expr_warnings(then_branch, sites, WarningExprRoot::Other, tokens);
            walk_expr_warnings(else_branch, sites, WarningExprRoot::Other, tokens);
        }
        ExprKind::Call { callee, args } => {
            walk_expr_warnings(callee, sites, WarningExprRoot::Other, tokens);
            for a in args {
                match a {
                    Arg::Labeled { value, .. } | Arg::Bare(value) | Arg::Spread(value) => {
                        walk_expr_warnings(value, sites, WarningExprRoot::Other, tokens);
                    }
                }
            }
        }
        ExprKind::List(els) => {
            for e in els {
                walk_expr_warnings(e, sites, WarningExprRoot::Other, tokens);
            }
        }
        ExprKind::Record(items) => {
            for item in items {
                match item {
                    RecordItem::Field { value, .. } | RecordItem::Spread(value) => {
                        walk_expr_warnings(value, sites, WarningExprRoot::Other, tokens);
                    }
                }
            }
        }
        ExprKind::DictLit(entries) => {
            for e in entries {
                walk_expr_warnings(&e.key, sites, WarningExprRoot::Other, tokens);
                walk_expr_warnings(&e.value, sites, WarningExprRoot::Other, tokens);
            }
        }
        ExprKind::Lambda { body, .. } => {
            walk_expr_warnings(body, sites, WarningExprRoot::Other, tokens)
        }
        ExprKind::Block(b) => walk_block_warnings(b, sites, WarningExprRoot::Other, tokens),
        ExprKind::If(i) => {
            walk_expr_warnings(&i.cond, sites, WarningExprRoot::Other, tokens);
            walk_block_warnings(&i.then, sites, WarningExprRoot::Other, tokens);
            if let Some(e) = &i.else_ {
                match e {
                    ElseBranch::Block(b) => {
                        walk_block_warnings(b, sites, WarningExprRoot::Other, tokens)
                    }
                    ElseBranch::If(inner) => {
                        // treat nested if as expression tree
                        walk_expr_warnings(
                            &Expr {
                                span: Span {
                                    file: FileId(0),
                                    start: 0,
                                    end: 0,
                                },
                                kind: ExprKind::If(inner.as_ref().clone()),
                            },
                            sites,
                            WarningExprRoot::Other,
                            tokens,
                        );
                    }
                }
            }
        }
        ExprKind::Match {
            scrutinee, arms, ..
        } => {
            walk_expr_warnings(scrutinee, sites, WarningExprRoot::Other, tokens);
            for arm in arms {
                if let Some(g) = &arm.guard {
                    walk_expr_warnings(g, sites, WarningExprRoot::Other, tokens);
                }
                walk_expr_warnings(&arm.body, sites, WarningExprRoot::Other, tokens);
            }
        }
        ExprKind::Template(t) => {
            for (hole, _) in &t.rest {
                walk_expr_warnings(hole, sites, WarningExprRoot::Other, tokens);
            }
        }
        ExprKind::Int(_)
        | ExprKind::Float(_)
        | ExprKind::Bool(_)
        | ExprKind::Str(_)
        | ExprKind::Void
        | ExprKind::Var(_)
        | ExprKind::CtorName(_) => {}
    }
}

// Test-only inject seams for the managed formatter worker (R-M3-13).
// Absent from production runtime; parallel tests cannot steal injection.
#[cfg(test)]
thread_local! {
    static WORKER_RESERVE_INJECT: std::cell::Cell<bool> = const { std::cell::Cell::new(false) };
    static WORKER_PANIC_INJECT: std::cell::RefCell<Option<String>> =
        const { std::cell::RefCell::new(None) };
    static CARRIER_SOURCE_RESERVE_INJECT: std::cell::Cell<bool> =
        const { std::cell::Cell::new(false) };
    static ANCHOR_SOURCE_RESERVE_INJECT: std::cell::Cell<bool> =
        const { std::cell::Cell::new(false) };
}

/// Install a one-shot panic payload for the next nested formatter worker.
/// Test-only; production builds do not compile this path.
#[cfg(test)]
pub(crate) fn inject_fmt_worker_panic_for_test(msg: impl Into<String>) {
    WORKER_PANIC_INJECT.with(|c| *c.borrow_mut() = Some(msg.into()));
}

fn reserve_formatter_buffer(exact: usize) -> Result<String, FormatError> {
    #[cfg(test)]
    if WORKER_RESERVE_INJECT.with(|c| c.replace(false)) {
        return Err(FormatError::with_phase(
            FormatPhase::OutputReservation,
            "formatter output reservation failed (injected)",
        ));
    }
    let mut buf = String::new();
    buf.try_reserve_exact(exact).map_err(|e| {
        FormatError::with_source(
            FormatPhase::OutputReservation,
            format!("formatter output reservation failed: {e}"),
            e,
        )
    })?;
    Ok(buf)
}

/// Precomputed paren-group membership and interval ownership index.
/// Built once per format so expression ownership never rescans the full set
/// per node (PLAN.md near-linear on shallow siblings).
struct GroupIndex {
    set: std::collections::HashSet<(u32, u32)>,
    /// Groups sorted by start ascending, then end descending (outer-first at
    /// equal start). Enables O(log n + k) candidate scans per expression.
    by_start: Vec<(u32, u32)>,
    /// Deterministic instrumentation: child-containment comparisons.
    #[cfg(test)]
    inspections: std::cell::Cell<u64>,
}

impl GroupIndex {
    fn build(groups: &std::collections::HashSet<(u32, u32)>) -> Self {
        let mut by_start: Vec<(u32, u32)> = groups.iter().copied().collect();
        by_start.sort_by_key(|&(s, e)| (s, std::cmp::Reverse(e)));
        GroupIndex {
            set: groups.clone(),
            by_start,
            #[cfg(test)]
            inspections: std::cell::Cell::new(0),
        }
    }

    fn contains(&self, span: (u32, u32)) -> bool {
        self.set.contains(&span)
    }

    #[cfg(test)]
    fn inspection_count(&self) -> u64 {
        self.inspections.get()
    }

    #[cfg(test)]
    fn note_containment_comparison(&self) {
        self.inspections.set(self.inspections.get() + 1);
    }

    /// Owned group layers for an expression span: candidates with
    /// `start ∈ [expr_start, expr_end)` that are not wholly inside a child.
    fn owned_layers(
        &self,
        expr_start: u32,
        expr_end: u32,
        children: &[(u32, u32)],
    ) -> Vec<(u32, u32)> {
        // Merge proper-child spans into sorted non-overlapping intervals so
        // containment is O(log C) per candidate, not a linear child scan
        // (R-M3-9 / PLAN.md near-linear shallow-sibling ownership).
        let mut intervals: Vec<(u32, u32)> = children
            .iter()
            .copied()
            .filter(|&(cs, ce)| ce > cs && (cs > expr_start || ce < expr_end))
            .collect();
        intervals.sort_by_key(|&(s, e)| (s, e));
        let mut merged: Vec<(u32, u32)> = Vec::with_capacity(intervals.len());
        for (s, e) in intervals {
            if let Some(last) = merged.last_mut() {
                if s <= last.1 {
                    last.1 = last.1.max(e);
                    continue;
                }
            }
            merged.push((s, e));
        }

        // Binary search for first group with start >= expr_start.
        let i = self.by_start.partition_point(|&(s, _)| s < expr_start);
        let mut layers = Vec::new();
        for &(s, e) in &self.by_start[i..] {
            if s >= expr_end {
                break;
            }
            if e > expr_end || e <= s {
                continue;
            }
            // Wholly contained in a proper child → child-owned.
            // Binary-search containment; instrumentation counts each key compare.
            if self.contained_in_merged_child(&merged, s, e) {
                continue;
            }
            layers.push((s, e));
        }
        // Outer-first: smaller start, then larger end.
        layers.sort_by_key(|&(s, e)| (s, std::cmp::Reverse(e)));
        layers
    }

    /// True when `(s, e)` is wholly inside a merged proper-child interval.
    fn contained_in_merged_child(&self, merged: &[(u32, u32)], s: u32, e: u32) -> bool {
        // Rightmost interval with start <= s. Count every predicate evaluation
        // so tests measure binary-search comparisons, not one post-search tick.
        let j = merged.partition_point(|&(cs, _)| {
            #[cfg(test)]
            self.note_containment_comparison();
            cs <= s
        });
        if j == 0 {
            return false;
        }
        let (cs, ce) = merged[j - 1];
        s >= cs && e <= ce
    }
}

mod printer;

fn is_whitespace_only_source(text: &str) -> bool {
    if text.is_empty() {
        return false;
    }
    let t = text.strip_prefix('\u{FEFF}').unwrap_or(text);
    t.chars().all(|c| matches!(c, ' ' | '\t' | '\n' | '\r'))
}

/// First provenance-verified delimiter token of `open_kind` in `[from, to)`.
fn find_matching_delim_open(
    tokens: &[crate::token::Token],
    from: u32,
    to: u32,
    open_kind: crate::token::TokenKind,
) -> Option<u32> {
    let start_i = tokens.partition_point(|t| t.span.start < from);
    for t in &tokens[start_i..] {
        if t.span.start >= to {
            break;
        }
        if std::mem::discriminant(&t.kind) == std::mem::discriminant(&open_kind) {
            return Some(t.span.start);
        }
    }
    None
}

/// Matching closer for the opener at `open_offset` using token depth
/// (R-M3-8 parameter-list boundaries). Returns the closer token start.
fn find_matching_delim_close(
    tokens: &[crate::token::Token],
    open_offset: u32,
    to: u32,
    open_kind: crate::token::TokenKind,
    close_kind: crate::token::TokenKind,
) -> Option<u32> {
    let start_i = tokens.partition_point(|t| t.span.start < open_offset);
    let mut depth = 0i32;
    let mut seen_open = false;
    for t in &tokens[start_i..] {
        if t.span.start >= to && seen_open && depth == 0 {
            break;
        }
        if t.span.start > to {
            break;
        }
        if std::mem::discriminant(&t.kind) == std::mem::discriminant(&open_kind)
            && (!seen_open || t.span.start >= open_offset)
        {
            if !seen_open && t.span.start != open_offset {
                // Skip until the designated opener.
                if t.span.start < open_offset {
                    continue;
                }
            }
            if t.span.start == open_offset || seen_open {
                depth += 1;
                seen_open = true;
            } else if !seen_open {
                continue;
            }
        } else if seen_open
            && std::mem::discriminant(&t.kind) == std::mem::discriminant(&close_kind)
        {
            depth -= 1;
            if depth == 0 {
                return Some(t.span.start);
            }
        }
        if t.span.start >= to && depth == 0 {
            break;
        }
    }
    None
}

/// True when `gap` is only horizontal WS, or horizontal WS plus a single
/// newline (optional CR) plus horizontal WS — the gap from a delimiter to an
/// immediately exterior same-line or own-line comment (R-M3-9).
fn gap_is_immediate_exterior(gap: &str) -> bool {
    let mut chars = gap.chars().peekable();
    while matches!(chars.peek(), Some(' ' | '\t')) {
        chars.next();
    }
    match chars.next() {
        None => true,
        Some('\n') => chars.all(|c| c == ' ' || c == '\t'),
        Some('\r') => {
            if chars.peek() == Some(&'\n') {
                chars.next();
            }
            chars.all(|c| c == ' ' || c == '\t')
        }
        _ => false,
    }
}

/// Clamp a byte index onto a UTF-8 char boundary without expanding past `len`.
/// `from` advances to the next boundary; `to` retreats to the previous one so
/// `[from, to)` never slices through a multibyte scalar (R-M3-13).
fn clamp_search_range(text: &str, from: u32, to: u32) -> Option<(usize, usize)> {
    let n = text.len();
    let mut start = (from as usize).min(n);
    let mut end = (to as usize).min(n);
    while start < n && !text.is_char_boundary(start) {
        start += 1;
    }
    while end > 0 && !text.is_char_boundary(end) {
        end -= 1;
    }
    if start >= end {
        return None;
    }
    Some((start, end))
}

fn find_spelling_offset(text: &str, from: u32, to: u32, spelling: &str) -> Option<u32> {
    if spelling.is_empty() {
        return None;
    }
    let (start, end) = clamp_search_range(text, from, to)?;
    let region = &text[start..end];
    let mut search_from = 0usize;
    while let Some(rel) = region[search_from..].find(spelling) {
        let abs = search_from + rel;
        // Reject matches that sit on a line after `//` (comment body).
        let line_start = region[..abs].rfind('\n').map(|i| i + 1).unwrap_or(0);
        let prefix = &region[line_start..abs];
        if prefix.contains("//") {
            search_from = abs + spelling.len();
            continue;
        }
        return Some((start + abs) as u32);
    }
    None
}

/// Last occurrence of `spelling` in `[from, to)` that is not inside a `//`
/// comment. Used for element-bounded nearest-prefix lookup (spreads, `type`).
fn find_spelling_offset_nearest_before(
    text: &str,
    from: u32,
    to: u32,
    spelling: &str,
) -> Option<u32> {
    if spelling.is_empty() {
        return None;
    }
    let (start, end) = match clamp_search_range(text, from, to) {
        Some(r) => r,
        None => return None,
    };
    let region = &text[start..end];
    let mut search_from = 0usize;
    let mut last = None;
    while let Some(rel) = region[search_from..].find(spelling) {
        let abs = search_from + rel;
        let line_start = region[..abs].rfind('\n').map(|i| i + 1).unwrap_or(0);
        let prefix = &region[line_start..abs];
        if !prefix.contains("//") {
            last = Some((start + abs) as u32);
        }
        search_from = abs + spelling.len();
    }
    last
}

fn decl_start(d: &Decl) -> u32 {
    match d {
        Decl::Function(f) => f.span.start,
        Decl::TypeAdt(t) => t.span.start,
        Decl::TypeAbstract(t) => t.span.start,
        Decl::TypeSubset(t) => t.span.start,
        Decl::Let(l) => l.span.start,
        Decl::Extern(e) => e.span.start,
        Decl::Test(t) => t.span.start,
    }
}

fn decl_end(d: &Decl) -> u32 {
    match d {
        Decl::Function(f) => f.span.end,
        Decl::TypeAdt(t) => t.span.end,
        Decl::TypeAbstract(t) => t.span.end,
        Decl::TypeSubset(t) => t.span.end,
        Decl::Let(l) => l.span.end,
        Decl::Extern(e) => e.span.end,
        Decl::Test(t) => t.span.end,
    }
}

#[cfg(test)]
mod tests;
