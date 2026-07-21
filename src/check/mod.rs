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
mod infer;
mod modules;
mod stdlib;
mod ty;

pub use call::{
    CallProtocol, CallProtocols, ReorderWarning, normalize_call_arg_order, proven_inert,
    reorder_args_for_print,
};
pub use modules::{CheckFileInput, ModuleGraph, build_graph};
pub use ty::Type;

use std::collections::HashMap;
use std::path::PathBuf;

use crate::ast::Module;
use crate::diag::{Diagnostic, FileId, SourceFile};

use infer::{check_graph, check_one};
use modules::normalize_path_key;
use stdlib::builtin_modules;

/// Outcome of type checking one or more modules.
#[derive(Debug)]
pub struct CheckResult {
    diagnostics: Vec<Diagnostic>,
    /// Call protocols keyed by module path, then call span start.
    protocols_by_module: HashMap<String, CallProtocols>,
    /// Single-module convenience: protocols for the primary file when checking one module.
    protocols: CallProtocols,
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
    let (diagnostics, protocols, _) =
        check_one(module_path.to_string(), module, &builtins, &[]);
    CheckResult {
        diagnostics,
        protocols_by_module: {
            let mut m = HashMap::new();
            m.insert(module_path.to_string(), protocols.clone());
            m
        },
        protocols,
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
pub fn check_source(
    name: &str,
    text: &str,
) -> CheckResult {
    use crate::diag::SourceFileInput;
    use crate::lexer;
    use crate::parser;

    let file = match SourceFile::new(SourceFileInput {
        id: FileId(0),
        name: name.into(),
        text: text.into(),
    }) {
        Ok(f) => f,
        Err(e) => {
            return CheckResult {
                diagnostics: vec![Diagnostic {
                    code: crate::diag::Code::E0502,
                    span: crate::diag::Span {
                        file: FileId(0),
                        start: 0,
                        end: 0,
                    },
                    message: format!("cannot load source: {e}"),
                    hint: None,
                }],
                protocols_by_module: HashMap::new(),
                protocols: CallProtocols::new(),
            };
        }
    };
    let lexed = lexer::lex(&file);
    if !lexed.diagnostics().is_empty() {
        return CheckResult {
            diagnostics: lexed.diagnostics().to_vec(),
            protocols_by_module: HashMap::new(),
            protocols: CallProtocols::new(),
        };
    }
    let parsed = match parser::parse(&file, lexed) {
        Ok(p) => p,
        Err(e) => {
            return CheckResult {
                diagnostics: vec![Diagnostic {
                    code: crate::diag::Code::E0502,
                    span: crate::diag::Span {
                        file: FileId(0),
                        start: 0,
                        end: 0,
                    },
                    message: format!("parse refused: {e}"),
                    hint: None,
                }],
                protocols_by_module: HashMap::new(),
                protocols: CallProtocols::new(),
            };
        }
    };
    if !parsed.diagnostics().is_empty() {
        return CheckResult {
            diagnostics: parsed.diagnostics().to_vec(),
            protocols_by_module: HashMap::new(),
            protocols: CallProtocols::new(),
        };
    }
    check_module(name, parsed.module())
}

/// Multi-file typecheck from path+text inputs (builds the module graph).
pub fn check_files(inputs: Vec<CheckFileInput>) -> CheckResult {
    let graph = build_graph(inputs);
    let primary = graph
        .order
        .first()
        .cloned()
        .or_else(|| graph.modules.keys().next().cloned())
        .unwrap_or_default();
    let (diagnostics, protocols_by_module) = check_graph(&graph);
    let protocols = protocols_by_module
        .get(&primary)
        .cloned()
        .unwrap_or_default();
    CheckResult {
        diagnostics,
        protocols_by_module,
        protocols,
    }
}

/// Convenience: typecheck paths already on disk (CLI helper).
pub fn check_paths(paths: &[PathBuf]) -> CheckResult {
    let mut inputs = Vec::new();
    for (i, path) in paths.iter().enumerate() {
        let text = match std::fs::read_to_string(path) {
            Ok(t) => t,
            Err(e) => {
                return CheckResult {
                    diagnostics: vec![Diagnostic {
                        code: crate::diag::Code::E0502,
                        span: crate::diag::Span {
                            file: FileId(i as u32),
                            start: 0,
                            end: 0,
                        },
                        message: format!("cannot read `{}`: {e}", path.display()),
                        hint: None,
                    }],
                    protocols_by_module: HashMap::new(),
                    protocols: CallProtocols::new(),
                };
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
pub fn module_key_for(path: &std::path::Path) -> String {
    normalize_path_key(path)
}
