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
    /// Stable module identity (`std/ono/list`, absolute `file:` path, …).
    pub path_key: String,
    /// Filesystem path used to read the source (and sibling shims).
    pub source_path: PathBuf,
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
/// against provided files (by path key), platform library paths (`nodejs/…`),
/// and the filesystem relative to the importer. Cycles are reported as E0501.
pub fn build_graph(inputs: Vec<CheckFileInput>) -> ModuleGraph {
    let builtins = stdlib::builtin_modules();
    let mut modules: HashMap<String, LoadedModule> = HashMap::new();
    let mut diagnostics = Vec::new();

    // Parse all primary inputs first.
    for input in inputs {
        let path_key = primary_module_key(&input.path);
        match load_from_text(
            path_key.clone(),
            input.path.clone(),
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

    // Resolve imports: work queue so transitive deps (including platform lib
    // modules) are loaded.
    let mut queue: Vec<String> = modules.keys().cloned().collect();
    let mut queued: HashMap<String, ()> = queue.iter().map(|k| (k.clone(), ())).collect();
    while let Some(key) = queue.pop() {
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
            let spec = match parse_import_spec(&import_path) {
                Ok(s) => s,
                Err(msg) => {
                    diagnostics.push(Diagnostic {
                        code: Code::E0502,
                        span,
                        message: format!("invalid import `{import_path}`: {msg}"),
                        hint: Some(
                            "examples: `ono:list`, `web:crypto`, `nodejs:net`, `native:io`, `file:./http.ono`"
                                .into(),
                        ),
                    });
                    continue;
                }
            };
            let resolved = resolve_import_path(
                modules.get(&key).map(|m| m.path_key.as_str()).unwrap_or(""),
                &import_path,
            );
            if modules.contains_key(&resolved) {
                continue;
            }
            // Still supported for residual signature-only packages (none today).
            if let ImportSpec::Std(ref pkg) = spec {
                if builtins.contains_key(pkg) {
                    continue;
                }
            }
            // Filesystem: `ono:` / `web:` / `nodejs:` under lib/, or user `file:`.
            // Package keys are stable ids (`std/ono/list`, `std/web/crypto`); load content from lib root.
            let file_path = match &spec {
                ImportSpec::Std(_) | ImportSpec::Platform(_) | ImportSpec::Web(_) | ImportSpec::Native(_) => {
                    resolve_lib_package_file(&resolved).unwrap_or_else(|| PathBuf::from(&resolved))
                }
                ImportSpec::File(_) => {
                    // Package-relative `file:./x.ono` may resolve to a lib key
                    // (`url/percent`); load from lib_root when present.
                    resolve_lib_package_file(&resolved)
                        .or_else(|| {
                            // Absolute / project-relative filesystem path.
                            let p = PathBuf::from(&resolved);
                            p.is_file().then_some(p)
                        })
                        .unwrap_or_else(|| PathBuf::from(&resolved))
                }
            };
            match std::fs::read_to_string(&file_path) {
                Ok(text) => {
                    let file_id = FileId(modules.len() as u32 + 1);
                    let display = file_path.as_os_str().to_os_string();
                    match load_from_text(
                        resolved.clone(),
                        file_path.clone(),
                        file_id,
                        display,
                        text,
                    ) {
                        Ok(loaded) => {
                            diagnostics.extend(loaded.parse_diagnostics.iter().cloned());
                            modules.insert(resolved.clone(), loaded);
                            if queued.insert(resolved.clone(), ()).is_none() {
                                queue.push(resolved);
                            }
                        }
                        Err(d) => diagnostics.push(d),
                    }
                }
                Err(_) => {
                    let hint = match &spec {
                        ImportSpec::Std(_) => Some(
                            "ono: package not found under ONO_LIB (expected `lib/std/ono/<name>.ono`)"
                                .into(),
                        ),
                        ImportSpec::Web(_) => Some(
                            "web: package not found under ONO_LIB (expected `lib/std/web/<name>.ono`)"
                                .into(),
                        ),
                        ImportSpec::Platform(_) => Some(
                            "nodejs: package not found under ONO_LIB (expected `lib/std/nodejs/<name>.ono`)"
                                .into(),
                        ),
                        ImportSpec::Native(_) => Some(
                            "native: package not found under ONO_LIB (expected `lib/std/native/<name>.ono`)"
                                .into(),
                        ),
                        _ => None,
                    };
                    diagnostics.push(Diagnostic {
                        code: Code::E0502,
                        span,
                        message: format!("module not found: `{import_path}`"),
                        hint,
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
    source_path: PathBuf,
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
            source_path,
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
            source_path,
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
/// open-buffer import resolution in the CLI and LSP.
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

/// Parsed import scheme (§11.1).
///
/// | Scheme | Example | Resolves to |
/// |--------|---------|-------------|
/// | `ono:` | `ono:list` | portable package under `lib/std/` |
/// | `web:` | `web:crypto` | Web API package `std/web/crypto` under `lib/web/` |
/// | `nodejs:` | `nodejs:net` | Node platform package `std/nodejs/net` under `lib/` |
/// | `file:` | `file:./http.ono` | filesystem path (`.ono` required) |
#[derive(Debug, Clone, PartialEq, Eq)]
enum ImportSpec {
    /// Portable package id under `lib/std/` (`std/ono/list`, `std/ono/url`, …).
    Std(String),
    /// Web API package id as stored on disk (`std/web/crypto`, `std/web/ui`, …).
    Web(String),
    /// Node platform package id as stored on disk (`std/nodejs/net`).
    Platform(String),
    /// Native host package id (`std/native/io`, …) — native target only.
    Native(String),
    /// Path relative to importer or absolute (`./http`, `/abs/mod`).
    File(String),
}

/// Map a single-segment `ono:` name to its stable package key under `lib/std/ono/`.
///
/// Public entry is always `lib/std/ono/{name}.ono` → key `std/ono/{name}`
/// (e.g. `ono:list`, `ono:url`, `ono:urlpattern`). Multi-file helpers live in
/// `lib/std/ono/{name}/` and are loaded via `file:./{name}/…` from the entry.
fn resolve_ono_package_key(name: &str) -> String {
    format!("std/ono/{name}")
}

/// Parse `ono:` / `web:` / `nodejs:` / `file:` import strings.
fn parse_import_spec(import_path: &str) -> Result<ImportSpec, String> {
    let Some((scheme, rest)) = import_path.split_once(':') else {
        return Err(
            "imports must use a scheme (`ono:…`, `web:…`, `nodejs:…`, `native:…`, or `file:…`)".into(),
        );
    };
    if rest.is_empty() {
        return Err(format!("empty path after `{scheme}:`"));
    }
    match scheme {
        "ono" => {
            // Portable packages: single name only (`ono:list`, `ono:url`).
            // Web APIs are `web:*`; Node I/O is `nodejs:*` — not nested under `ono:`.
            if rest.contains('/') {
                Err(
                    "ono: packages are a single name (`ono:list`, `ono:url`); Web APIs use `web:…`, Node uses `nodejs:…`"
                        .into(),
                )
            } else {
                Ok(ImportSpec::Std(resolve_ono_package_key(rest)))
            }
        }
        "web" => {
            if rest.contains('/') || rest.contains("..") {
                return Err("web: package must be a single name (`web:crypto`)".into());
            }
            Ok(ImportSpec::Web(format!("std/web/{rest}")))
        }
        "nodejs" => {
            if rest.contains('/') || rest.contains("..") {
                return Err("nodejs: package must be a single name (`nodejs:net`)".into());
            }
            Ok(ImportSpec::Platform(format!("std/nodejs/{rest}")))
        }
        "native" => {
            if rest.contains('/') || rest.contains("..") {
                return Err("native: package must be a single name (`native:io`)".into());
            }
            Ok(ImportSpec::Native(format!("std/native/{rest}")))
        }
        "file" => {
            if !(rest.starts_with("./") || rest.starts_with("../") || rest.starts_with('/')) {
                return Err(
                    "file: path must be relative (`file:./http.ono`) or absolute (`file:/…/x.ono`)"
                        .into(),
                );
            }
            if !rest.ends_with(".ono") {
                return Err(
                    "file: path must include the `.ono` extension (`file:./http.ono`)".into(),
                );
            }
            Ok(ImportSpec::File(rest.to_string()))
        }
        other => Err(format!(
            "unknown import scheme `{other}:` (use `ono:`, `web:`, `nodejs:`, `native:`, or `file:`)"
        )),
    }
}

/// True when the written import string is a valid scheme form.
#[cfg(test)]
fn import_path_is_allowed(import_path: &str) -> bool {
    parse_import_spec(import_path).is_ok()
}

/// Resolve an import path to a stable module path key.
///
/// Written form uses schemes (`ono:list`, `web:crypto`, `nodejs:net`, `file:./http.ono`).
///
/// **R-STD-INTRINSIC:** `ono:`, `web:`, and `nodejs:` packages use **stable package ids**
/// as keys (`std/ono/list`, `std/web/crypto`, `std/nodejs/net`) — not absolute filesystem
/// paths — so type home modules match syntax wiring and stay independent of
/// `ONO_LIB` layout. `file:` imports resolve to package keys when under `lib/`,
/// else filesystem path keys.
pub fn resolve_import_path(importer_key: &str, import_path: &str) -> String {
    match parse_import_spec(import_path) {
        Ok(ImportSpec::Std(pkg)) | Ok(ImportSpec::Web(pkg)) | Ok(ImportSpec::Platform(pkg)) | Ok(ImportSpec::Native(pkg)) => pkg,
        Ok(ImportSpec::File(path_spec)) => resolve_file_import_key(importer_key, &path_spec),
        Err(_) => {
            // Caller should have rejected; keep previous relative join as last resort.
            let importer = Path::new(importer_key);
            let base = importer.parent().unwrap_or_else(|| Path::new("."));
            normalize_path_key(&base.join(format!("{import_path}.ono")))
        }
    }
}

/// Resolve a `file:` import to a stable module key.
fn resolve_file_import_key(importer_key: &str, path_spec: &str) -> String {
    // Prefer resolving relative to the importer's real file under lib/ when the
    // importer is a package key (`std/ono/url`) or an absolute path under lib.
    if let Some(joined) = resolve_file_import_path(importer_key, path_spec) {
        if let Some(rel) = lib_relative_source(&joined) {
            let s = rel.to_string_lossy();
            if let Some(stem) = s.strip_suffix(".ono") {
                return stem.to_string();
            }
        }
        return normalize_path_key(&joined);
    }
    let importer = Path::new(importer_key);
    let base = importer.parent().unwrap_or_else(|| Path::new("."));
    normalize_path_key(&base.join(path_spec))
}

/// Filesystem path for a `file:` import relative to the importer module.
fn resolve_file_import_path(importer_key: &str, path_spec: &str) -> Option<PathBuf> {
    // Package key importer: `std/ono/url` → lib/std/ono/url.ono
    if let Some(root) = lib_root() {
        let as_pkg_file = root.join(format!("{importer_key}.ono"));
        if as_pkg_file.is_file() {
            let base = as_pkg_file.parent()?;
            return Some(clean_path_components(&base.join(path_spec)));
        }
    }
    // Absolute / existing filesystem importer key.
    let importer = Path::new(importer_key);
    if importer.is_file() || importer_key.ends_with(".ono") {
        let base = importer.parent().unwrap_or_else(|| Path::new("."));
        return Some(clean_path_components(&base.join(path_spec)));
    }
    None
}

/// Path key for a primary source file: `lib/std/ono/foo.ono` → `std/ono/foo`,
/// `lib/std/ono/url/host.ono` → `std/ono/url/host`, else normalize.
pub fn primary_module_key(path: &Path) -> String {
    if let Some(rel) = lib_relative_source(path) {
        let s = rel.to_string_lossy();
        if let Some(stem) = s.strip_suffix(".ono") {
            return stem.to_string();
        }
    }
    // Also match non-canonicalized paths under a known lib root.
    if let Some(root) = lib_root() {
        if let Ok(rel) = path.strip_prefix(&root) {
            let s = rel.to_string_lossy();
            if let Some(stem) = s.strip_suffix(".ono") {
                return stem.to_string();
            }
        }
    }
    normalize_path_key(path)
}

/// True when the **resolved** key is a Node platform library (`std/nodejs/…`).
pub fn is_platform_lib_path(import_path: &str) -> bool {
    import_path.starts_with("std/nodejs/")
        || import_path.starts_with("nodejs/") // legacy key
        || import_path
            .strip_prefix("nodejs:")
            .is_some_and(|rest| !rest.is_empty() && !rest.contains('/'))
}

/// True when the package id is a native host library (`std/native/…`).
pub fn is_native_lib_path(import_path: &str) -> bool {
    import_path.starts_with("std/native/")
        || import_path
            .strip_prefix("native:")
            .is_some_and(|rest| !rest.is_empty() && !rest.contains('/'))
}

/// True when the package id is a Web API library (`std/web/…`).
#[allow(dead_code)]
pub fn is_web_lib_path(import_path: &str) -> bool {
    import_path.starts_with("std/web/")
        || import_path.starts_with("web/") // legacy key
        || import_path
            .strip_prefix("web:")
            .is_some_and(|rest| !rest.is_empty() && !rest.contains('/'))
}

/// True when the package id is under `lib/std/` (`std/ono/…`, `std/nodejs/…`, `std/web/…`).
pub fn is_std_lib_path(import_path: &str) -> bool {
    import_path.starts_with("std/")
        || import_path
            .strip_prefix("ono:")
            .is_some_and(|rest| !rest.is_empty() && !rest.contains('/'))
}

/// Absolute path to `lib/` (platform packages). Override with `ONO_LIB`.
///
/// Search order:
/// 1. `ONO_LIB` when set **and** a directory (invalid/empty values fall through)
/// 2. `CARGO_MANIFEST_DIR/lib` (dev builds)
/// 3. Walk-up from process cwd (LSP often starts at the worktree root)
/// 4. Walk-up from the running executable
pub fn lib_root() -> Option<PathBuf> {
    if let Ok(p) = std::env::var("ONO_LIB") {
        if !p.is_empty() {
            let path = PathBuf::from(&p);
            if path.is_dir() {
                return Some(std::fs::canonicalize(&path).unwrap_or(path));
            }
            // Set but unusable: fall through so monorepo discovery still works.
        }
    }
    let manifest = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("lib");
    if manifest.is_dir() {
        return Some(std::fs::canonicalize(&manifest).unwrap_or(manifest));
    }
    if let Ok(cwd) = std::env::current_dir() {
        if let Some(found) = walk_up_lib(&cwd) {
            return Some(found);
        }
    }
    if let Ok(exe) = std::env::current_exe() {
        if let Some(dir) = exe.parent() {
            if let Some(found) = walk_up_lib(dir) {
                return Some(found);
            }
        }
    }
    None
}

fn walk_up_lib(start: &Path) -> Option<PathBuf> {
    let mut dir = start.to_path_buf();
    for _ in 0..32 {
        let candidate = dir.join("lib");
        // Prefer a real std tree (`lib/std/ono` or `lib/std/nodejs`) over an empty `lib/`.
        let has_std = candidate.join("std/ono").is_dir()
            || candidate.join("std/nodejs").is_dir()
            || candidate.join("std").is_dir();
        if has_std || candidate.is_dir() {
            if has_std {
                return Some(std::fs::canonicalize(&candidate).unwrap_or(candidate));
            }
        }
        if !dir.pop() {
            break;
        }
    }
    None
}

/// Map package keys (`std/nodejs/net`, `std/ono/list`, `std/ono/url`) → `<lib_root>/…/*.ono`.
fn resolve_lib_package_file(import_path: &str) -> Option<PathBuf> {
    let root = lib_root()?;
    let rel = if import_path.starts_with("ono:") {
        let name = import_path.trim_start_matches("ono:");
        format!("{}.ono", resolve_ono_package_key(name))
    } else if import_path.ends_with(".ono") {
        import_path.to_string()
    } else {
        format!("{import_path}.ono")
    };
    let file = root.join(&rel);
    if file.is_file() { Some(file) } else { None }
}

/// Map `std/nodejs/net` → `<lib_root>/std/nodejs/net.ono` when the file exists.
#[allow(dead_code)]
fn resolve_platform_lib_file(import_path: &str) -> Option<PathBuf> {
    resolve_lib_package_file(import_path)
}

/// Relative path of a source file under the lib root, if any (`std/nodejs/net.ono`).
pub fn lib_relative_source(source_path: &Path) -> Option<PathBuf> {
    let root = lib_root()?;
    let source = std::fs::canonicalize(source_path).unwrap_or_else(|_| source_path.to_path_buf());
    source.strip_prefix(&root).ok().map(|p| p.to_path_buf())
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
            // Resolve schemes first (`ono:list` → `std/ono/list`).
            let dep = resolve_import_path(key, path);
            if builtins.contains_key(&dep) {
                continue;
            }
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
        ImportKind::Plain => Some(binding_name_from_import_string(&imp.path.value)),
        ImportKind::Alias(name) => Some(name.name.clone()),
        ImportKind::Named(_) => None, // items bound individually
    }
}

/// Binder for a plain import: last path segment of the scheme-specific part.
/// `ono:list` → `list`, `nodejs:net` → `net`, `file:./http.ono` → `http`.
fn binding_name_from_import_string(import_path: &str) -> String {
    let rest = import_path
        .split_once(':')
        .map(|(_, r)| r)
        .unwrap_or(import_path);
    rest.rsplit('/')
        .next()
        .unwrap_or(rest)
        .trim_start_matches("./")
        .trim_end_matches(".ono")
        .to_string()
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
                value: "ono:list".into(),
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

    #[test]
    fn import_schemes() {
        assert!(import_path_is_allowed("ono:list"));
        // Nested ono: paths rejected (host packages are not under ono:).
        assert!(!import_path_is_allowed("ono:web/http"));
        assert!(import_path_is_allowed("web:crypto"));
        assert!(import_path_is_allowed("nodejs:net"));
        assert!(import_path_is_allowed("file:./http.ono"));
        assert!(import_path_is_allowed("file:../util.ono"));
        assert!(import_path_is_allowed("file:/abs/mod.ono"));
        assert!(!import_path_is_allowed("file:./http"));
        assert!(!import_path_is_allowed("file:../util"));
        assert!(!import_path_is_allowed("http"));
        assert!(!import_path_is_allowed("./http"));
        assert!(!import_path_is_allowed("std/ono/list"));
        assert!(!import_path_is_allowed("std/nodejs/net"));
        assert!(!import_path_is_allowed("std/web/crypto"));
        assert!(!import_path_is_allowed("file:http"));
        assert_eq!(
            parse_import_spec("ono:list").unwrap(),
            ImportSpec::Std("std/ono/list".into())
        );
        assert_eq!(
            parse_import_spec("ono:url").unwrap(),
            ImportSpec::Std("std/ono/url".into())
        );
        assert_eq!(
            parse_import_spec("ono:urlpattern").unwrap(),
            ImportSpec::Std("std/ono/urlpattern".into())
        );
        assert_eq!(
            parse_import_spec("web:crypto").unwrap(),
            ImportSpec::Web("std/web/crypto".into())
        );
        assert_eq!(
            parse_import_spec("nodejs:net").unwrap(),
            ImportSpec::Platform("std/nodejs/net".into())
        );
        assert_eq!(binding_name_from_import_string("file:./http.ono"), "http");
        assert_eq!(binding_name_from_import_string("nodejs:net"), "net");
        assert_eq!(binding_name_from_import_string("web:crypto"), "crypto");
    }
}
