//! Type checker (M4–M5): module graph, name resolution, bidirectional
//! inference, exhaustiveness, comparability, call protocols, and stdlib.
//!
//! Public surface is intentionally small (AGENTS.md law 7):
//! - [`check_module`] / [`check_files`] — typecheck APIs
//! - [`CheckResult`] — diagnostics + call protocols
//! - [`CallProtocol`] / [`normalize_call_arg_order`] / [`reorder_args_for_print`]
//!   — R-M3-1/2 formatter hooks

mod arith_overload;
mod call;
mod comparable;
mod env;
mod error;
mod exhaust;
mod fixed_width;
mod flow;
mod index_access;
mod infer;
mod intrinsics;
mod modules;
mod pattern_util;
mod relevant;
mod stdlib;
mod to_bool;
mod to_string;
mod ty;

pub use intrinsics::{
    BYTES_MODULE, DECODE_MODULE, LIST_MODULE, OPTION_MODULE, RESULT_MODULE, ASYNC_RESULT_MODULE,
    is_std_intrinsic_type_name, module_for_intrinsic_type,
};

pub use arith_overload::{ArithOpTarget, ArithOpTargets};
pub use call::{
    CallProtocol, CallProtocols, ReorderWarning, normalize_call_arg_order, proven_inert,
    reorder_args_for_print,
};
pub use fixed_width::{ArithDomain, ArithDomains, FixedWidthLits, apply_fixed_width_literal_wraps};
pub use index_access::{
    DictLitAsDict, EmptyDictLits, IndexTarget, IndexTargets, VnodeStringCoercions,
};
pub use modules::{
    CheckFileInput, ModuleGraph, build_graph, import_binding_name, is_platform_lib_path,
    lib_relative_source, lib_root, normalize_path_key, primary_module_key, resolve_import_path,
};
pub use flow::PayloadUnwraps;
pub use to_bool::{ToBoolTarget, ToBoolTargets, mangled_to_bool_name};
pub use to_string::{TemplateToString, TemplateToStrings, mangled_to_string_name};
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
    /// Declaration-order parameter labels for function types (hover shows
    /// `item: T` instead of bare `T`).
    pub param_labels: Option<Vec<String>>,
}

impl TypeAtEntry {
    /// User-facing type string, with param labels when available.
    pub fn display_pretty(&self) -> String {
        self.ty
            .display_pretty_with_labels(self.param_labels.as_deref())
    }
}

/// Public shape field for IDE field completion (after `.` / `?.`).
#[derive(Debug, Clone)]
pub struct ShapeFieldInfo {
    pub name: String,
    pub ty_display: String,
    pub private: bool,
}

/// Exported name on a module path for IDE `mod.` completion.
#[derive(Debug, Clone)]
pub struct ModuleExportInfo {
    pub name: String,
    pub ty_display: String,
    /// `true` for functions / values; `false` for constructors.
    pub is_function: bool,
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
    /// Numeric arithmetic Ok domains (span start → domain) per module.
    arith_domains_by_module: HashMap<String, ArithDomains>,
    /// Untagged template holes → resolved `toString` targets per module.
    template_to_strings_by_module: HashMap<String, TemplateToStrings>,
    /// Operator spans → resolved arith overloads per module.
    arith_op_targets_by_module: HashMap<String, ArithOpTargets>,
    /// Operand spans → resolved `toBool` targets per module (R-TOBOOL).
    to_bool_targets_by_module: HashMap<String, ToBoolTargets>,
    /// Index expression spans → Record/Dict get targets (R-RECORD-INDEX).
    index_targets_by_module: HashMap<String, IndexTargets>,
    /// Empty `{}` spans typed as Dict (R-DICT-LITERAL).
    empty_dict_lits_by_module: HashMap<String, EmptyDictLits>,
    /// Non-empty expression-key braces typed as Dict (not default Record).
    dict_lit_as_dict_by_module: HashMap<String, DictLitAsDict>,
    /// Var use spans that codegen as `.value` (R-FLOW-REFINE payload unwrap).
    payload_unwraps_by_module: HashMap<String, PayloadUnwraps>,
    /// String exprs in VNode position → codegen as `Text(…)` (R-JSX).
    vnode_string_coercions_by_module: HashMap<String, VnodeStringCoercions>,
    /// Single-ctor shape fields keyed by `(home_module, type_name)`.
    shape_fields: HashMap<(String, String), Vec<ShapeFieldInfo>>,
    /// Exported values/ctors per module path (`std/ono/list`, …) for `mod.` completion.
    module_exports: HashMap<String, Vec<ModuleExportInfo>>,
}

impl CheckResult {
    pub fn diagnostics(&self) -> &[Diagnostic] {
        &self.diagnostics
    }

    pub fn has_errors(&self) -> bool {
        !self.diagnostics.is_empty()
    }

    /// Record / single-ctor shape fields visible from `viewer_home` for `ty`.
    /// Used by LSP field completion after `.`.
    pub fn fields_for(&self, ty: &Type, viewer_home: &str) -> Vec<(String, String)> {
        match ty {
            Type::Record(fields) => fields
                .iter()
                .map(|(n, t)| (n.clone(), t.display_pretty()))
                .collect(),
            Type::Named { name, module, .. } => {
                let Some(fields) = self.shape_fields.get(&(module.clone(), name.clone())) else {
                    return Vec::new();
                };
                fields
                    .iter()
                    .filter(|f| !f.private || module == viewer_home)
                    .map(|f| (f.name.clone(), f.ty_display.clone()))
                    .collect()
            }
            _ => Vec::new(),
        }
    }

    /// Value/ctor exports of a module path (e.g. `std/ono/list` for `list.`).
    pub fn exports_for_module(&self, module_path: &str) -> &[ModuleExportInfo] {
        self.module_exports
            .get(module_path)
            .map(|v| v.as_slice())
            .unwrap_or(&[])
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

    /// Arithmetic Ok domains for a module (codegen bounds checks).
    pub fn arith_domains_for(&self, module_path: &str) -> Option<&ArithDomains> {
        self.arith_domains_by_module.get(module_path)
    }

    pub fn arith_domains_by_module_map(&self) -> &HashMap<String, ArithDomains> {
        &self.arith_domains_by_module
    }

    /// Template-hole `toString` targets for a module (codegen).
    pub fn template_to_strings_for(&self, module_path: &str) -> Option<&TemplateToStrings> {
        self.template_to_strings_by_module.get(module_path)
    }

    pub fn template_to_strings_by_module_map(&self) -> &HashMap<String, TemplateToStrings> {
        &self.template_to_strings_by_module
    }

    pub fn arith_op_targets_for(&self, module_path: &str) -> Option<&ArithOpTargets> {
        self.arith_op_targets_by_module.get(module_path)
    }

    pub fn arith_op_targets_by_module_map(&self) -> &HashMap<String, ArithOpTargets> {
        &self.arith_op_targets_by_module
    }

    pub fn to_bool_targets_for(&self, module_path: &str) -> Option<&ToBoolTargets> {
        self.to_bool_targets_by_module.get(module_path)
    }

    pub fn to_bool_targets_by_module_map(&self) -> &HashMap<String, ToBoolTargets> {
        &self.to_bool_targets_by_module
    }

    pub fn index_targets_for(&self, module_path: &str) -> Option<&IndexTargets> {
        self.index_targets_by_module.get(module_path)
    }

    pub fn index_targets_by_module_map(&self) -> &HashMap<String, IndexTargets> {
        &self.index_targets_by_module
    }

    pub fn empty_dict_lits_for(&self, module_path: &str) -> Option<&EmptyDictLits> {
        self.empty_dict_lits_by_module.get(module_path)
    }

    pub fn empty_dict_lits_by_module_map(&self) -> &HashMap<String, EmptyDictLits> {
        &self.empty_dict_lits_by_module
    }

    pub fn dict_lit_as_dict_for(&self, module_path: &str) -> Option<&DictLitAsDict> {
        self.dict_lit_as_dict_by_module.get(module_path)
    }

    pub fn dict_lit_as_dict_by_module_map(&self) -> &HashMap<String, DictLitAsDict> {
        &self.dict_lit_as_dict_by_module
    }

    pub fn payload_unwraps_for(&self, module_path: &str) -> Option<&PayloadUnwraps> {
        self.payload_unwraps_by_module.get(module_path)
    }

    pub fn payload_unwraps_by_module_map(&self) -> &HashMap<String, PayloadUnwraps> {
        &self.payload_unwraps_by_module
    }

    pub fn vnode_string_coercions_for(&self, module_path: &str) -> Option<&VnodeStringCoercions> {
        self.vnode_string_coercions_by_module.get(module_path)
    }

    pub fn vnode_string_coercions_by_module_map(
        &self,
    ) -> &HashMap<String, VnodeStringCoercions> {
        &self.vnode_string_coercions_by_module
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
        arith_domains_by_module: HashMap::new(),
        template_to_strings_by_module: HashMap::new(),
        arith_op_targets_by_module: HashMap::new(),
        to_bool_targets_by_module: HashMap::new(),
        index_targets_by_module: HashMap::new(),
        empty_dict_lits_by_module: HashMap::new(),
        dict_lit_as_dict_by_module: HashMap::new(),
        payload_unwraps_by_module: HashMap::new(),
        vnode_string_coercions_by_module: HashMap::new(),
        shape_fields: HashMap::new(),
        module_exports: HashMap::new(),
    }
}

pub(crate) fn shape_fields_from_adts(
    adts: &ty::AdtTable,
) -> HashMap<(String, String), Vec<ShapeFieldInfo>> {
    let mut out = HashMap::new();
    for ((module, name), adt) in adts {
        if let Some(fields) = adt.single_shape_fields() {
            out.insert(
                (module.clone(), name.clone()),
                fields
                    .iter()
                    .map(|f| ShapeFieldInfo {
                        name: f.name.clone(),
                        ty_display: f.ty.display_pretty(),
                        private: f.private,
                    })
                    .collect(),
            );
        }
    }
    out
}

pub(crate) fn module_exports_from_binding(mb: &env::ModuleBinding) -> Vec<ModuleExportInfo> {
    let mut out = Vec::new();
    for (name, overloads) in &mb.exports {
        let ty_display = overloads
            .first()
            .map(|v| {
                let labels = v.protocol.as_ref().map(|p| p.labels.as_slice());
                let pretty = v.ty.display_pretty_with_labels(labels);
                if overloads.len() > 1 {
                    format!("{pretty} (+{} overloads)", overloads.len() - 1)
                } else {
                    pretty
                }
            })
            .unwrap_or_else(|| "…".into());
        out.push(ModuleExportInfo {
            name: name.clone(),
            ty_display,
            is_function: true,
        });
    }
    for (name, ctor) in &mb.ctor_exports {
        out.push(ModuleExportInfo {
            name: name.clone(),
            ty_display: ctor.result.display_pretty(),
            is_function: false,
        });
    }
    out.sort_by(|a, b| a.name.cmp(&b.name));
    out
}

/// Typecheck one already-parsed module with stdlib available.
///
/// `module_path` is the stable key used for home-module abstraction equations
/// (typically the normalized filesystem path, or a synthetic name in tests).
pub fn check_module(module_path: &str, module: &Module) -> CheckResult {
    let builtins = builtin_modules();
    let (
        diagnostics,
        protocols,
        exports,
        type_info,
        adts,
        fixed_width_lits,
        arith_domains,
        template_to_strings,
        arith_op_targets,
        to_bool_targets,
        index_targets,
        empty_dict_lits,
        dict_lit_as_dict,
        payload_unwraps,
        vnode_string_coercions,
    ) = check_one(module_path.to_string(), module, &builtins, &[]);
    let mut module_exports = HashMap::new();
    for (path, mb) in &builtins {
        module_exports.insert(path.clone(), module_exports_from_binding(mb));
    }
    module_exports.insert(
        module_path.to_string(),
        module_exports_from_binding(&exports),
    );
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
        arith_domains_by_module: {
            let mut m = HashMap::new();
            m.insert(module_path.to_string(), arith_domains);
            m
        },
        template_to_strings_by_module: {
            let mut m = HashMap::new();
            m.insert(module_path.to_string(), template_to_strings);
            m
        },
        arith_op_targets_by_module: {
            let mut m = HashMap::new();
            m.insert(module_path.to_string(), arith_op_targets);
            m
        },
        to_bool_targets_by_module: {
            let mut m = HashMap::new();
            m.insert(module_path.to_string(), to_bool_targets);
            m
        },
        index_targets_by_module: {
            let mut m = HashMap::new();
            m.insert(module_path.to_string(), index_targets);
            m
        },
        empty_dict_lits_by_module: {
            let mut m = HashMap::new();
            m.insert(module_path.to_string(), empty_dict_lits);
            m
        },
        dict_lit_as_dict_by_module: {
            let mut m = HashMap::new();
            m.insert(module_path.to_string(), dict_lit_as_dict);
            m
        },
        payload_unwraps_by_module: {
            let mut m = HashMap::new();
            m.insert(module_path.to_string(), payload_unwraps);
            m
        },
        vnode_string_coercions_by_module: {
            let mut m = HashMap::new();
            m.insert(module_path.to_string(), vnode_string_coercions);
            m
        },
        shape_fields: shape_fields_from_adts(&adts),
        module_exports,
    }
}

/// Typecheck one source file: parse is the caller's responsibility; this only
/// runs the checker on a clean module. Prefer [`check_source`] for the full path.
pub fn check_parsed(file: &SourceFile, module: &Module, module_path: &str) -> CheckResult {
    let _ = file;
    check_module(module_path, module)
}

/// Lex, parse, and typecheck a single in-memory source (test helper / simple path).
///
/// Uses the module graph so `ono:*` / `nodejs:*` packages under `lib/` resolve
/// the same way as CLI `check` / `build`.
pub fn check_source(name: &str, text: &str) -> CheckResult {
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
    let (
        diagnostics,
        protocols_by_module,
        type_info_by_module,
        fixed_width_lits_by_module,
        arith_domains_by_module,
        template_to_strings_by_module,
        arith_op_targets_by_module,
        to_bool_targets_by_module,
        index_targets_by_module,
        empty_dict_lits_by_module,
        dict_lit_as_dict_by_module,
        payload_unwraps_by_module,
        vnode_string_coercions_by_module,
        shape_fields,
        module_exports,
    ) = check_graph(graph);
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
        arith_domains_by_module,
        template_to_strings_by_module,
        arith_op_targets_by_module,
        to_bool_targets_by_module,
        index_targets_by_module,
        empty_dict_lits_by_module,
        dict_lit_as_dict_by_module,
        payload_unwraps_by_module,
        vnode_string_coercions_by_module,
        shape_fields,
        module_exports,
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
/// `lib/std/*` and `lib/nodejs/*` use stable package ids (`std/ono/list`).
pub fn module_key_for(path: &std::path::Path) -> String {
    modules::primary_module_key(path)
}
