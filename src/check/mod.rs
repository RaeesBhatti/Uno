//! Type checker (M4–M5): module graph, name resolution, bidirectional
//! inference, exhaustiveness, comparability, call protocols, and stdlib.
//!
//! Public surface is intentionally small (AGENTS.md law 7):
//! - [`check_module`] / [`check_files`] — typecheck APIs
//! - [`CheckResult`] — diagnostics + call protocols
//! - [`CallProtocol`] / [`normalize_call_arg_order`] / [`reorder_args_for_print`]
//!   — R-M3-1/2 formatter hooks

mod call;
mod comparable;
mod env;
mod error;
mod exhaust;
mod fixed_width;
mod infer;
mod intrinsics;
mod modules;
mod stdlib;
mod ty;

pub use intrinsics::{
    BYTES_MODULE, DECODE_MODULE, LIST_MODULE, OPTION_MODULE, RESULT_MODULE, TASK_MODULE,
    is_std_intrinsic_type_name, module_for_intrinsic_type,
};

pub use call::{
    CallProtocol, CallProtocols, ReorderWarning, normalize_call_arg_order, proven_inert,
    reorder_args_for_print,
};
pub use fixed_width::{FixedWidthLits, apply_fixed_width_literal_wraps};
pub use modules::{
    CheckFileInput, ModuleGraph, build_graph, import_binding_name, is_platform_lib_path,
    lib_relative_source, lib_root, normalize_path_key, primary_module_key, resolve_import_path,
};
pub use ty::Type;

use std::collections::HashMap;
use std::path::PathBuf;

use crate::ast::Module;
use crate::diag::{Diagnostic, FileId, SourceFile};

use infer::{check_graph, check_one};
use stdlib::builtin_modules;

/// One span-associated type recorded during checking (for IDE hover).
#[derive(Debug, Clone)]
pub struct TypeAtEntry {
    pub start: u32,
    pub end: u32,
    pub ty: Type,
    pub name: Option<String>,
}

/// Per-module type-at-position map produced by the checker.
#[derive(Debug, Clone, Default)]
pub struct TypeInfo {
    entries: Vec<TypeAtEntry>,
}

impl TypeInfo {
    pub(crate) fn from_entries(entries: Vec<TypeAtEntry>) -> Self {
        TypeInfo { entries }
    }

    pub fn entries(&self) -> &[TypeAtEntry] {
        &self.entries
    }

    /// Tightest span containing `byte` (exclusive end). Named bindings win ties.
    pub fn type_at(&self, byte: u32) -> Option<&TypeAtEntry> {
        self.entries
            .iter()
            .filter(|e| e.start <= byte && byte < e.end)
            .min_by(|a, b| {
                let wa = a.end.saturating_sub(a.start);
                let wb = b.end.saturating_sub(b.start);
                wa.cmp(&wb).then_with(|| match (&a.name, &b.name) {
                    (Some(_), None) => std::cmp::Ordering::Less,
                    (None, Some(_)) => std::cmp::Ordering::Greater,
                    _ => std::cmp::Ordering::Equal,
                })
            })
    }
}

/// Outcome of type checking one or more modules.
#[derive(Debug)]
pub struct CheckResult {
    diagnostics: Vec<Diagnostic>,
    /// Call protocols keyed by module path, then call span start.
    protocols_by_module: HashMap<String, CallProtocols>,
    /// Single-module convenience: protocols for the primary file when checking one module.
    protocols: CallProtocols,
    /// Type-at-position info keyed by module path.
    type_info_by_module: HashMap<String, TypeInfo>,
    /// Single-module convenience: type info for the primary file.
    type_info: TypeInfo,
    /// Fixed-width int literal coercions (span start → ctor name) per module.
    fixed_width_lits_by_module: HashMap<String, FixedWidthLits>,
}

impl CheckResult {
    pub fn diagnostics(&self) -> &[Diagnostic] {
        &self.diagnostics
    }

    pub fn has_errors(&self) -> bool {
        !self.diagnostics.is_empty()
    }

    /// Protocols for the primary (single-file) check.
    pub fn protocols(&self) -> &CallProtocols {
        &self.protocols
    }

    pub fn protocols_for(&self, module_path: &str) -> Option<&CallProtocols> {
        self.protocols_by_module.get(module_path)
    }

    /// Full map of module path → call protocols (for multi-file emit).
    pub fn protocols_by_module_map(&self) -> &HashMap<String, CallProtocols> {
        &self.protocols_by_module
    }

    /// Type-at-position info for the primary (single-file) check.
    pub fn type_info(&self) -> &TypeInfo {
        &self.type_info
    }

    /// Type-at-position info for a module path key (see [`module_key_for`]).
    pub fn type_info_for(&self, module_path: &str) -> Option<&TypeInfo> {
        self.type_info_by_module.get(module_path)
    }

    /// Fixed-width literal wraps for a module (apply before emit).
    pub fn fixed_width_lits_for(&self, module_path: &str) -> Option<&FixedWidthLits> {
        self.fixed_width_lits_by_module.get(module_path)
    }

    pub fn fixed_width_lits_by_module_map(&self) -> &HashMap<String, FixedWidthLits> {
        &self.fixed_width_lits_by_module
    }
}

fn empty_check_result(diagnostics: Vec<Diagnostic>) -> CheckResult {
    CheckResult {
        diagnostics,
        protocols_by_module: HashMap::new(),
        protocols: CallProtocols::new(),
        type_info_by_module: HashMap::new(),
        type_info: TypeInfo::default(),
        fixed_width_lits_by_module: HashMap::new(),
    }
}

/// Typecheck one already-parsed module with stdlib available.
///
/// `module_path` is the stable key used for home-module abstraction equations
/// (typically the normalized filesystem path, or a synthetic name in tests).
pub fn check_module(
    module_path: &str,
    module: &Module,
) -> CheckResult {
    let builtins = builtin_modules();
    let (diagnostics, protocols, _, type_info, fixed_width_lits) =
        check_one(module_path.to_string(), module, &builtins, &[]);
    CheckResult {
        diagnostics,
        protocols_by_module: {
            let mut m = HashMap::new();
            m.insert(module_path.to_string(), protocols.clone());
            m
        },
        protocols,
        type_info_by_module: {
            let mut m = HashMap::new();
            m.insert(module_path.to_string(), type_info.clone());
            m
        },
        type_info,
        fixed_width_lits_by_module: {
            let mut m = HashMap::new();
            m.insert(module_path.to_string(), fixed_width_lits);
            m
        },
    }
}

/// Typecheck one source file: parse is the caller's responsibility; this only
/// runs the checker on a clean module. Prefer [`check_source`] for the full path.
pub fn check_parsed(
    file: &SourceFile,
    module: &Module,
    module_path: &str,
) -> CheckResult {
    let _ = file;
    check_module(module_path, module)
}

/// Lex, parse, and typecheck a single in-memory source (test helper / simple path).
///
/// Uses the module graph so `ono:*` / `nodejs:*` packages under `lib/` resolve
/// the same way as CLI `check` / `build`.
pub fn check_source(
    name: &str,
    text: &str,
) -> CheckResult {
    check_files(vec![CheckFileInput {
        path: std::path::PathBuf::from(name),
        display_name: name.into(),
        text: text.into(),
        file_id: FileId(0),
    }])
}

/// Multi-file typecheck from path+text inputs (builds the module graph).
pub fn check_files(inputs: Vec<CheckFileInput>) -> CheckResult {
    let graph = build_graph(inputs);
    check_files_from_graph(&graph)
}

/// Typecheck an already-built module graph (shared by `check` and `build`).
pub fn check_files_from_graph(graph: &ModuleGraph) -> CheckResult {
    let primary = graph
        .order
        .first()
        .cloned()
        .or_else(|| graph.modules.keys().next().cloned())
        .unwrap_or_default();
    let (diagnostics, protocols_by_module, type_info_by_module, fixed_width_lits_by_module) =
        check_graph(graph);
    let protocols = protocols_by_module
        .get(&primary)
        .cloned()
        .unwrap_or_default();
    let type_info = type_info_by_module
        .get(&primary)
        .cloned()
        .unwrap_or_default();
    CheckResult {
        diagnostics,
        protocols_by_module,
        protocols,
        type_info_by_module,
        type_info,
        fixed_width_lits_by_module,
    }
}

/// Convenience: typecheck paths already on disk (CLI helper).
pub fn check_paths(paths: &[PathBuf]) -> CheckResult {
    let mut inputs = Vec::new();
    for (i, path) in paths.iter().enumerate() {
        let text = match std::fs::read_to_string(path) {
            Ok(t) => t,
            Err(e) => {
                return empty_check_result(vec![Diagnostic {
                    code: crate::diag::Code::E0502,
                    span: crate::diag::Span {
                        file: FileId(i as u32),
                        start: 0,
                        end: 0,
                    },
                    message: format!("cannot read `{}`: {e}", path.display()),
                    hint: None,
                }]);
            }
        };
        inputs.push(CheckFileInput {
            path: path.clone(),
            display_name: path.as_os_str().to_os_string(),
            text,
            file_id: FileId(i as u32),
        });
    }
    check_files(inputs)
}

/// Build a path key for an in-memory or on-disk file.
///
/// `lib/std/*` and `lib/nodejs/*` use stable package ids (`std/list`).
pub fn module_key_for(path: &std::path::Path) -> String {
    modules::primary_module_key(path)
}
