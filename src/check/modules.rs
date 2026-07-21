//! Module graph: import resolution, cycle detection, multi-file loading (§11).

use std::collections::HashMap;
use std::path::{Path, PathBuf};

use crate::ast::{Import, ImportKind, Module};
use crate::diag::{Code, Diagnostic, FileId, SourceFile, SourceFileInput, Span};
use crate::lexer;
use crate::parser;

use super::env::ModuleBinding;
use super::stdlib;

/// One loaded source module (user file or already-parsed).
pub struct LoadedModule {
    pub path_key: String,
    pub file: SourceFile,
    pub module: Module,
    pub parse_diagnostics: Vec<Diagnostic>,
}

impl std::fmt::Debug for LoadedModule {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("LoadedModule")
            .field("path_key", &self.path_key)
            .field("parse_diagnostics", &self.parse_diagnostics.len())
            .field("imports", &self.module.imports.len())
            .field("decls", &self.module.decls.len())
            .finish_non_exhaustive()
    }
}

/// Result of building the module graph for a check run.
#[derive(Debug)]
pub struct ModuleGraph {
    /// path_key → loaded module (user files only; stdlib is separate).
    pub modules: HashMap<String, LoadedModule>,
    /// Topological order of path_keys (dependencies before dependents).
    pub order: Vec<String>,
    pub diagnostics: Vec<Diagnostic>,
    pub builtins: HashMap<String, ModuleBinding>,
}

/// Input unit for multi-file check: display path + source text.
#[derive(Debug)]
pub struct CheckFileInput {
    pub path: PathBuf,
    pub display_name: std::ffi::OsString,
    pub text: String,
    pub file_id: FileId,
}

/// Build a graph from explicitly provided files. Non-stdlib imports resolve
/// against provided files (by path key) and, when missing, against the
/// filesystem relative to the importer. Cycles are reported as E0501.
pub fn build_graph(inputs: Vec<CheckFileInput>) -> ModuleGraph {
    let builtins = stdlib::builtin_modules();
    let mut modules: HashMap<String, LoadedModule> = HashMap::new();
    let mut diagnostics = Vec::new();

    // Parse all primary inputs first.
    for input in inputs {
        let path_key = normalize_path_key(&input.path);
        match load_from_text(
            path_key.clone(),
            input.file_id,
            input.display_name,
            input.text,
        ) {
            Ok(loaded) => {
                diagnostics.extend(loaded.parse_diagnostics.iter().cloned());
                modules.insert(path_key, loaded);
            }
            Err(d) => diagnostics.push(d),
        }
    }

    // Resolve imports: load missing non-stdlib modules from the filesystem.
    let primary_keys: Vec<String> = modules.keys().cloned().collect();
    for key in primary_keys {
        let imports: Vec<(String, Span)> = {
            let Some(loaded) = modules.get(&key) else {
                continue;
            };
            loaded
                .module
                .imports
                .iter()
                .map(|imp| (imp.path.value.clone(), imp.span))
                .collect()
        };
        for (import_path, span) in imports {
            if builtins.contains_key(&import_path) {
                continue;
            }
            let resolved = resolve_import_path(
                modules.get(&key).map(|m| m.path_key.as_str()).unwrap_or(""),
                &import_path,
            );
            if modules.contains_key(&resolved) {
                continue;
            }
            // Try filesystem.
            let path = PathBuf::from(&resolved);
            match std::fs::read_to_string(&path) {
                Ok(text) => {
                    let file_id = FileId(modules.len() as u32 + 1);
                    let display = path.as_os_str().to_os_string();
                    match load_from_text(resolved.clone(), file_id, display, text) {
                        Ok(loaded) => {
                            diagnostics.extend(loaded.parse_diagnostics.iter().cloned());
                            modules.insert(resolved, loaded);
                        }
                        Err(d) => diagnostics.push(d),
                    }
                }
                Err(_) => {
                    // Only report missing if this is a "real" path-like import.
                    // Missing modules among provided set are E0502 at use site.
                    diagnostics.push(Diagnostic {
                        code: Code::E0502,
                        span,
                        message: format!("module not found: `{import_path}`"),
                        hint: None,
                    });
                }
            }
        }
    }

    // Cycle detection + topological order (Kahn / DFS).
    let (order, cycle_diags) = topo_order(&modules, &builtins);
    diagnostics.extend(cycle_diags);

    ModuleGraph {
        modules,
        order,
        diagnostics,
        builtins,
    }
}

fn load_from_text(
    path_key: String,
    file_id: FileId,
    display_name: std::ffi::OsString,
    text: String,
) -> Result<LoadedModule, Diagnostic> {
    let file = match SourceFile::new(SourceFileInput {
        id: file_id,
        name: display_name,
        text,
    }) {
        Ok(f) => f,
        Err(e) => {
            return Err(Diagnostic {
                code: Code::E0502,
                span: Span {
                    file: file_id,
                    start: 0,
                    end: 0,
                },
                message: format!("cannot load module `{path_key}`: {e}"),
                hint: None,
            });
        }
    };
    let lexed = lexer::lex(&file);
    if !lexed.diagnostics().is_empty() {
        let diags = lexed.diagnostics().to_vec();
        return Ok(LoadedModule {
            path_key,
            file,
            module: Module {
                imports: vec![],
                decls: vec![],
            },
            parse_diagnostics: diags,
        });
    }
    match parser::parse(&file, lexed) {
        Ok(parsed) => Ok(LoadedModule {
            path_key,
            file,
            module: parsed.module().clone(),
            parse_diagnostics: parsed.diagnostics().to_vec(),
        }),
        Err(err) => Err(Diagnostic {
            code: Code::E0502,
            span: Span {
                file: file_id,
                start: 0,
                end: 0,
            },
            message: format!("cannot parse module `{path_key}`: {err}"),
            hint: None,
        }),
    }
}

/// Normalize a filesystem path to a stable string key.
///
/// Prefer `canonicalize` when the path exists. When it does not (unsaved
/// buffers, synthetic test paths), collapse `.` / `..` components so that
/// `dir/./lib.ono` and `dir/lib.ono` share a key — required for multi-file
/// open-buffer import resolution in the LSP.
pub fn normalize_path_key(path: &Path) -> String {
    let canon = std::fs::canonicalize(path).unwrap_or_else(|_| clean_path_components(path));
    canon.to_string_lossy().replace('\\', "/")
}

fn clean_path_components(path: &Path) -> PathBuf {
    use std::path::Component;
    let mut out = PathBuf::new();
    for c in path.components() {
        match c {
            Component::CurDir => {}
            Component::ParentDir => {
                // Only pop a normal component; preserve leading `..` / roots.
                match out.components().next_back() {
                    Some(Component::Normal(_)) => {
                        out.pop();
                    }
                    _ => out.push(c),
                }
            }
            other => out.push(other),
        }
    }
    out
}

fn resolve_import_path(importer_key: &str, import_path: &str) -> String {
    if import_path.starts_with("std/") || import_path.starts_with("web/") {
        return import_path.to_string();
    }
    let importer = Path::new(importer_key);
    let base = importer.parent().unwrap_or_else(|| Path::new("."));
    let candidate = if import_path.ends_with(".ono") {
        base.join(import_path)
    } else {
        base.join(format!("{import_path}.ono"))
    };
    normalize_path_key(&candidate)
}

fn topo_order(
    modules: &HashMap<String, LoadedModule>,
    builtins: &HashMap<String, ModuleBinding>,
) -> (Vec<String>, Vec<Diagnostic>) {
    let mut edges: HashMap<String, Vec<String>> = HashMap::new();
    let mut indeg: HashMap<String, usize> = HashMap::new();
    for key in modules.keys() {
        indeg.entry(key.clone()).or_insert(0);
        edges.entry(key.clone()).or_default();
    }
    for (key, loaded) in modules {
        for imp in &loaded.module.imports {
            let path = &imp.path.value;
            if builtins.contains_key(path) {
                continue;
            }
            let dep = resolve_import_path(key, path);
            if modules.contains_key(&dep) {
                edges.entry(dep.clone()).or_default().push(key.clone());
                *indeg.entry(key.clone()).or_insert(0) += 1;
                indeg.entry(dep).or_insert(0);
            }
        }
    }

    let mut queue: Vec<String> = indeg
        .iter()
        .filter(|(_, d)| **d == 0)
        .map(|(k, _)| k.clone())
        .collect();
    queue.sort(); // deterministic
    let mut order = Vec::new();
    let mut remaining = indeg.clone();
    while let Some(n) = queue.pop() {
        order.push(n.clone());
        if let Some(succs) = edges.get(&n) {
            for s in succs {
                if let Some(d) = remaining.get_mut(s) {
                    *d = d.saturating_sub(1);
                    if *d == 0 {
                        queue.push(s.clone());
                        queue.sort();
                    }
                }
            }
        }
    }

    let mut diags = Vec::new();
    if order.len() != modules.len() {
        // Find a cycle for the error message.
        let in_cycle: Vec<&String> = remaining
            .iter()
            .filter(|(k, d)| modules.contains_key(*k) && **d > 0)
            .map(|(k, _)| k)
            .collect();
        let chain = in_cycle
            .iter()
            .map(|s| s.as_str())
            .collect::<Vec<_>>()
            .join(" → ");
        // Attach to the first import edge of the first cyclic module.
        let span = in_cycle
            .first()
            .and_then(|k| modules.get(*k))
            .and_then(|m| m.module.imports.first())
            .map(|i| i.span)
            .unwrap_or(Span {
                file: FileId(0),
                start: 0,
                end: 0,
            });
        diags.push(Diagnostic {
            code: Code::E0501,
            span,
            message: format!("cycle in module imports: {chain}"),
            hint: None,
        });
        // Still return partial order so checking can proceed on acyclic subset.
    }
    (order, diags)
}

/// Resolve the binding name introduced by an import (§11.1).
pub fn import_binding_name(imp: &Import) -> Option<String> {
    match &imp.kind {
        ImportKind::Plain => {
            // Last path segment after `/`.
            let path = &imp.path.value;
            path.rsplit('/').next().map(|s| s.to_string())
        }
        ImportKind::Alias(name) => Some(name.name.clone()),
        ImportKind::Named(_) => None, // items bound individually
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn plain_import_binding_is_last_segment() {
        let imp = Import {
            span: Span {
                file: FileId(0),
                start: 0,
                end: 1,
            },
            path: crate::ast::StringLit {
                value: "std/list".into(),
                span: Span {
                    file: FileId(0),
                    start: 0,
                    end: 1,
                },
            },
            kind: ImportKind::Plain,
        };
        assert_eq!(import_binding_name(&imp).as_deref(), Some("list"));
    }
}
