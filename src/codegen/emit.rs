//! Declaration and expression emission to readable ESM (M6 / §14).

use std::collections::HashMap;
use std::path::{Path, PathBuf};

use crate::ast::{
    Arg, BinaryOp, Block, BlockItem, CtorKind, Decl, ElseBranch, Expr, ExprKind, ExternDecl,
    FunctionDecl, IfExpr, Import, ImportItem, ImportKind, LambdaParam, LetDecl, LetLhs, Module,
    PipeOp, RecordItem, TemplateTag, TypeAdtDecl, UnaryOp,
};
use crate::check::{
    ArithDomain, ArithDomains, ArithOpTargets, CallProtocol, CallProtocols, DictLitAsDict,
    EmptyDictLits, IndexTarget, IndexTargets, PayloadUnwraps, TemplateToStrings, ToBoolTargets,
    VnodeStringCoercions, import_binding_name, mangled_to_bool_name, mangled_to_string_name,
};

use super::match_emit::{bind_pattern, js_ident, js_string, match_condition};
use super::runtime_path::{self, RuntimeLayout, copy_runtime_into, resolve_runtime_root};
use super::tail::{is_self_call, needs_tail_loop};

/// Forms that must emit as statements inside a block so `return` / self-tail
/// `continue` are not trapped in expression IIFEs.
fn is_block_control_stmt(e: &Expr) -> bool {
    matches!(
        e.kind,
        ExprKind::If(_)
            | ExprKind::Match { .. }
            | ExprKind::Block(_)
            | ExprKind::Return(_)
            | ExprKind::Produce(_)
            | ExprKind::Panic(_)
    )
}

/// Failure during emit or build (IO / configuration). Not used for type errors
/// — those are refused before emit (dirty gate).
#[derive(Debug)]
pub struct EmitError {
    message: String,
}

impl EmitError {
    pub fn new(message: impl Into<String>) -> Self {
        EmitError {
            message: message.into(),
        }
    }

    pub fn message(&self) -> &str {
        &self.message
    }
}

impl std::fmt::Display for EmitError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{}", self.message)
    }
}

impl std::error::Error for EmitError {}

/// One module ready for emission.
#[derive(Debug)]
pub struct EmitInput<'a> {
    /// Normalized module path key (checker).
    pub module_path: &'a str,
    /// Absolute filesystem path of the source `.ono` (for relative imports).
    pub source_path: &'a Path,
    /// Absolute path of the output `.mjs` file.
    pub output_path: &'a Path,
    pub module: &'a Module,
    pub protocols: &'a CallProtocols,
    /// Numeric arithmetic Ok domains (span start → domain) for bounds checks.
    pub arith_domains: &'a ArithDomains,
    /// Operator spans → type-directed overload targets (R-ARITH-OVERLOAD).
    pub arith_op_targets: &'a ArithOpTargets,
    /// Untagged template holes → `toString` targets (R-TEMPLATE-TOSTRING).
    pub template_to_strings: &'a TemplateToStrings,
    /// Operand spans → `toBool` targets (R-TOBOOL).
    pub to_bool_targets: &'a ToBoolTargets,
    /// Index spans → Record/Dict get targets (R-RECORD-INDEX).
    pub index_targets: &'a IndexTargets,
    /// Empty `{}` spans typed as Dict (R-DICT-LITERAL).
    pub empty_dict_lits: &'a EmptyDictLits,
    /// Expression-key braces typed as Dict (not default Record).
    pub dict_lit_as_dict: &'a DictLitAsDict,
    /// Var use spans that must emit `.value` (R-FLOW-REFINE payload unwrap).
    pub payload_unwraps: &'a PayloadUnwraps,
    /// String exprs in VNode position → emit as `Text(…)` (R-JSX).
    pub vnode_string_coercions: &'a VnodeStringCoercions,
    /// path_key → output `.mjs` path for user modules.
    pub user_module_outputs: &'a HashMap<String, PathBuf>,
    /// Runtime layout (copied under out).
    pub runtime: &'a RuntimeLayout,
}

/// Product of emitting one module.
#[derive(Debug)]
pub struct EmitResult {
    pub source: String,
    pub output_path: PathBuf,
}

/// Emit one Ono module to ESM source text.
pub fn emit_module(input: EmitInput<'_>) -> Result<EmitResult, EmitError> {
    let mut emitter = Emitter::new(input);
    let source = emitter.emit()?;
    Ok(EmitResult {
        source,
        output_path: emitter.output_path.clone(),
    })
}

/// Full program build: emit all modules, copy runtime.
#[derive(Debug)]
pub struct BuildOutput {
    pub written: Vec<PathBuf>,
    pub out_dir: PathBuf,
    pub runtime_dir: PathBuf,
}

/// Build options for [`build_program`].
pub struct BuildProgramInput<'a> {
    pub out_dir: &'a Path,
    /// Modules in any order; all must be typecheck-clean.
    pub modules: Vec<BuildModule<'a>>,
}

pub struct BuildModule<'a> {
    pub module_path: String,
    pub source_path: PathBuf,
    pub module: &'a Module,
    pub protocols: &'a CallProtocols,
    pub arith_domains: &'a ArithDomains,
    pub arith_op_targets: &'a ArithOpTargets,
    pub template_to_strings: &'a TemplateToStrings,
    pub to_bool_targets: &'a ToBoolTargets,
    pub index_targets: &'a IndexTargets,
    pub empty_dict_lits: &'a EmptyDictLits,
    pub dict_lit_as_dict: &'a DictLitAsDict,
    pub payload_unwraps: &'a PayloadUnwraps,
    pub vnode_string_coercions: &'a VnodeStringCoercions,
}

/// Emit every module under `out_dir` and copy runtime. Does **not** typecheck.
pub fn build_program(input: BuildProgramInput<'_>) -> Result<BuildOutput, EmitError> {
    let out_dir = input.out_dir.to_path_buf();
    std::fs::create_dir_all(&out_dir)
        .map_err(|e| EmitError::new(format!("cannot create out dir {}: {e}", out_dir.display())))?;

    let source_root = resolve_runtime_root().map_err(EmitError::new)?;
    let out_runtime = copy_runtime_into(&out_dir, &source_root).map_err(EmitError::new)?;
    let runtime = RuntimeLayout {
        source_root,
        out_runtime: out_runtime.clone(),
    };

    // Map each module to an output path mirroring the source basename.
    let mut user_module_outputs: HashMap<String, PathBuf> = HashMap::new();
    for m in &input.modules {
        let out = module_output_path(&out_dir, &m.source_path, &m.module_path);
        user_module_outputs.insert(m.module_path.clone(), out);
    }

    let mut written = Vec::new();
    for m in &input.modules {
        let output_path = user_module_outputs
            .get(&m.module_path)
            .cloned()
            .ok_or_else(|| EmitError::new("internal: missing output path"))?;
        if let Some(parent) = output_path.parent() {
            std::fs::create_dir_all(parent)
                .map_err(|e| EmitError::new(format!("cannot create {}: {e}", parent.display())))?;
        }
        let result = emit_module(EmitInput {
            module_path: &m.module_path,
            source_path: &m.source_path,
            output_path: &output_path,
            module: m.module,
            protocols: m.protocols,
            arith_domains: m.arith_domains,
            arith_op_targets: m.arith_op_targets,
            template_to_strings: m.template_to_strings,
            to_bool_targets: m.to_bool_targets,
            index_targets: m.index_targets,
            empty_dict_lits: m.empty_dict_lits,
            dict_lit_as_dict: m.dict_lit_as_dict,
            payload_unwraps: m.payload_unwraps,
            vnode_string_coercions: m.vnode_string_coercions,
            user_module_outputs: &user_module_outputs,
            runtime: &runtime,
        })?;
        std::fs::write(&output_path, result.source.as_bytes())
            .map_err(|e| EmitError::new(format!("cannot write {}: {e}", output_path.display())))?;
        // Platform lib modules may ship sibling `*.mjs` shims (extern targets).
        // Copy them next to the emitted file; never overwrite the emitted module.
        copy_sibling_mjs_shims(&m.source_path, &output_path)?;
        written.push(output_path);
    }

    Ok(BuildOutput {
        written,
        out_dir,
        runtime_dir: out_runtime,
    })
}

/// Output path for an emitted module.
///
/// User sources: `<out>/<stem>.mjs`. Platform library sources under `lib/`
/// nest as `<out>/<lib-relative-stem>.mjs` (e.g. `out/std/nodejs/net.mjs`).
fn module_output_path(out_dir: &Path, source_path: &Path, module_path: &str) -> PathBuf {
    // Stable package ids (`std/ono/list`, `std/web/crypto`, `std/nodejs/net`) nest under out/.
    if module_path.starts_with("std/") {
        return out_dir.join(format!("{module_path}.mjs"));
    }
    // Legacy keys (pre-layout) if any remain.
    if module_path.starts_with("web/") || module_path.starts_with("nodejs/") {
        return out_dir.join(format!("std/{module_path}.mjs"));
    }
    if let Some(rel) = crate::check::lib_relative_source(source_path) {
        let mut mjs = rel;
        mjs.set_extension("mjs");
        return out_dir.join(mjs);
    }
    let stem = source_path
        .file_stem()
        .and_then(|s| s.to_str())
        .unwrap_or("module");
    out_dir.join(format!("{stem}.mjs"))
}

/// Copy non-emitted sibling `*.mjs` files from a source module's directory
/// into the emit directory (e.g. `net_shim.mjs` next to `net.ono`).
///
/// Skips any file whose name equals the emitted module basename so a
/// same-named source `.mjs` cannot clobber the Ono emit product.
fn copy_sibling_mjs_shims(source_path: &Path, output_path: &Path) -> Result<(), EmitError> {
    let Some(src_dir) = source_path.parent() else {
        return Ok(());
    };
    let Some(out_dir) = output_path.parent() else {
        return Ok(());
    };
    let emitted_name = output_path.file_name().map(|s| s.to_os_string());
    let entries = match std::fs::read_dir(src_dir) {
        Ok(e) => e,
        Err(e) => {
            return Err(EmitError::new(format!(
                "cannot read source dir {}: {e}",
                src_dir.display()
            )));
        }
    };
    for entry in entries {
        let entry = entry.map_err(|e| {
            EmitError::new(format!("cannot read entry in {}: {e}", src_dir.display()))
        })?;
        let path = entry.path();
        if path.extension().and_then(|s| s.to_str()) != Some("mjs") {
            continue;
        }
        let name = path.file_name().map(|s| s.to_os_string());
        if name == emitted_name {
            // Do not overwrite the just-emitted Ono module with a same-named shim.
            continue;
        }
        let dest = out_dir.join(path.file_name().unwrap_or_default());
        std::fs::copy(&path, &dest).map_err(|e| {
            EmitError::new(format!(
                "cannot copy shim {} → {}: {e}",
                path.display(),
                dest.display()
            ))
        })?;
    }
    Ok(())
}

// ─────────────────────────── emitter ───────────────────────────

struct Emitter<'a> {
    module: &'a Module,
    protocols: &'a CallProtocols,
    arith_domains: &'a ArithDomains,
    arith_op_targets: &'a ArithOpTargets,
    template_to_strings: &'a TemplateToStrings,
    to_bool_targets: &'a ToBoolTargets,
    index_targets: &'a IndexTargets,
    empty_dict_lits: &'a EmptyDictLits,
    dict_lit_as_dict: &'a DictLitAsDict,
    payload_unwraps: &'a PayloadUnwraps,
    vnode_string_coercions: &'a VnodeStringCoercions,
    output_path: PathBuf,
    source_path: PathBuf,
    user_module_outputs: &'a HashMap<String, PathBuf>,
    runtime: &'a RuntimeLayout,
    /// Temporary counter for match/temps.
    tmp: u32,
    /// Current function name for self-tail detection (None outside functions).
    current_fn: Option<String>,
    /// Parameter names of current function (declaration order) for tail rebind.
    current_params: Vec<String>,
    /// When emitting a tail-loop body, self-calls become continue.
    in_tail_loop: bool,
    // ADT shape field labels for constructor-spread emission.
    shape_fields: HashMap<String, Vec<String>>,
    /// Synthetic imports for template `toString` (module path → JS alias).
    to_string_imports: HashMap<String, String>,
    /// How many functions with each name already emitted (overload mangling).
    fn_overload_counts: HashMap<String, u32>,
}

impl<'a> Emitter<'a> {
    fn new(input: EmitInput<'a>) -> Self {
        let mut shape_fields = HashMap::new();

        for decl in &input.module.decls {
            if let Decl::TypeAdt(adt) = decl {
                let multi = adt.ctors.len() > 1;
                for ctor in &adt.ctors {
                    let name = ctor.name.name.clone();
                    match &ctor.kind {
                        CtorKind::Shape(fields) => {
                            let labels: Vec<String> =
                                fields.iter().map(|f| f.name.name.clone()).collect();
                            shape_fields.insert(name, labels);
                            let _ = multi;
                        }
                        _ => {}
                    }
                }
            }
        }

        Emitter {
            module: input.module,
            protocols: input.protocols,
            arith_domains: input.arith_domains,
            arith_op_targets: input.arith_op_targets,
            template_to_strings: input.template_to_strings,
            to_bool_targets: input.to_bool_targets,
            index_targets: input.index_targets,
            empty_dict_lits: input.empty_dict_lits,
            dict_lit_as_dict: input.dict_lit_as_dict,
            payload_unwraps: input.payload_unwraps,
            vnode_string_coercions: input.vnode_string_coercions,
            output_path: input.output_path.to_path_buf(),
            source_path: input.source_path.to_path_buf(),
            user_module_outputs: input.user_module_outputs,
            runtime: input.runtime,
            tmp: 0,
            current_fn: None,
            current_params: Vec::new(),
            in_tail_loop: false,
            shape_fields,
            to_string_imports: HashMap::new(),
            fn_overload_counts: HashMap::new(),
        }
    }

    fn arith_domain_arg(&self, span_start: u32) -> String {
        let domain = self
            .arith_domains
            .get(&span_start)
            .copied()
            .unwrap_or(ArithDomain::Int);
        format!("\"{}\"", domain.as_str())
    }

    fn fresh(&mut self, prefix: &str) -> String {
        let n = self.tmp;
        self.tmp += 1;
        format!("__{prefix}{n}")
    }

    fn emit(&mut self) -> Result<String, EmitError> {
        let mut body = String::new();

        // Imports
        for imp in &self.module.imports {
            body.push_str(&self.emit_import(imp)?);
        }

        // Extern blocks first (bindings).
        for decl in &self.module.decls {
            if let Decl::Extern(ext) = decl {
                body.push_str(&self.emit_extern(ext)?);
            }
        }

        // Type ADTs → constructor functions.
        for decl in &self.module.decls {
            if let Decl::TypeAdt(adt) = decl {
                body.push_str(&self.emit_adt(adt));
            }
        }

        // Abstract types: no runtime.

        // Lets and functions (skip tests).
        for decl in &self.module.decls {
            match decl {
                Decl::Let(l) => body.push_str(&self.emit_let_decl(l)),
                Decl::Function(f) => body.push_str(&self.emit_function(f)),
                Decl::Test(_) => {
                    // Stripped from build output (project cut / §13.1).
                }
                Decl::TypeAdt(_) | Decl::TypeAbstract(_) | Decl::TypeSubset(_) | Decl::Extern(_) => {}
            }
        }

        // Synthetic imports for template-hole toString (collected during body emit).
        let mut ts_imports = String::new();
        let mut paths: Vec<_> = self.to_string_imports.keys().cloned().collect();
        paths.sort();
        for module_path in paths {
            let alias = self.to_string_imports[&module_path].clone();
            let spec = self.import_spec_for_module_path(&module_path)?;
            ts_imports.push_str(&format!("import * as {alias} from {};\n", js_string(&spec)));
        }

        let mut out = String::new();
        // Runtime import (helpers + prelude ctors).
        let rt = runtime_path::import_path_to_runtime(
            &self.output_path,
            &self.runtime.out_runtime,
            "ono_runtime",
        );
        out.push_str(&format!("import * as __ono from {};\n", js_string(&rt)));
        out.push_str(
            "const { Some, None, Ok, Err, Overflow, DivisionByZero, string: __template } = __ono;\n",
        );
        out.push('\n');
        out.push_str(&ts_imports);
        out.push_str(&body);
        Ok(out)
    }

    /// Resolve a package/module path key to a relative ESM import specifier.
    fn import_spec_for_module_path(&self, module_path: &str) -> Result<String, EmitError> {
        if let Some(rest) = module_path.strip_prefix("std/") {
            let pkg = format!("std/{rest}");
            let std_on_graph = self.user_module_outputs.contains_key(&pkg)
                || self.user_module_outputs.keys().any(|k| {
                    k.ends_with(&format!("/{pkg}.ono")) || k.ends_with(&format!("{pkg}.ono"))
                });
            if std_on_graph {
                if let Some(out) = self.user_module_outputs.get(&pkg) {
                    return Ok(runtime_path::import_path_between(&self.output_path, out));
                }
                // Fall through to runtime copy when graph key shape differs.
            }
            return Ok(runtime_path::import_path_to_runtime(
                &self.output_path,
                &self.runtime.out_runtime,
                &pkg,
            ));
        }
        if let Some(out) = self.user_module_outputs.get(module_path) {
            return Ok(runtime_path::import_path_between(&self.output_path, out));
        }
        // Suffix match (absolute path keys).
        if let Some((_, out)) = self
            .user_module_outputs
            .iter()
            .find(|(k, _)| k.ends_with(module_path) || module_path.ends_with(k.as_str()))
        {
            return Ok(runtime_path::import_path_between(&self.output_path, out));
        }
        Err(EmitError::new(format!(
            "internal: no emit target for template toString module `{module_path}`"
        )))
    }

    fn ensure_to_string_alias(&mut self, module_path: &str) -> String {
        if let Some(a) = self.to_string_imports.get(module_path) {
            return a.clone();
        }
        let raw = module_path
            .rsplit('/')
            .next()
            .unwrap_or(module_path)
            .trim_end_matches(".ono");
        let stem: String = raw
            .chars()
            .map(|c| if c.is_ascii_alphanumeric() { c } else { '_' })
            .collect();
        let alias = format!("__ts_{stem}");
        self.to_string_imports
            .insert(module_path.to_string(), alias.clone());
        alias
    }

    fn emit_import(&self, imp: &Import) -> Result<String, EmitError> {
        let path = &imp.path.value;
        // Schemes: `ono:list` → `lib/std/ono/list.ono` when on the build graph
        // (emitted under `out/std/`). Incomplete graphs fall back to
        // `lib/runtime/std/*.mjs` (copied to `out/runtime/std/`).
        let importer_key = crate::check::module_key_for(&self.source_path);
        let resolved_key = crate::check::resolve_import_path(&importer_key, path);
        let std_pkg = std_package_key(&resolved_key, path);
        let std_on_graph = std_pkg.as_ref().is_some_and(|pkg| {
            self.user_module_outputs.contains_key(pkg)
                || self.user_module_outputs.keys().any(|k| {
                    k.ends_with(&format!("/{pkg}.ono")) || k.ends_with(&format!("{pkg}.ono"))
                })
        });
        let spec = if let Some(pkg) = std_pkg.as_ref().filter(|_| !std_on_graph) {
            runtime_path::import_path_to_runtime(&self.output_path, &self.runtime.out_runtime, pkg)
        } else {
            // User / lib module: same resolution as the checker.
            let resolved = resolve_user_import(&self.source_path, path);
            let key = crate::check::module_key_for(&resolved);
            let target = self
                .user_module_outputs
                .get(&key)
                .or_else(|| self.user_module_outputs.get(&resolved_key))
                .or_else(|| {
                    // Try matching by file stem / path suffix.
                    self.user_module_outputs.iter().find_map(|(k, v)| {
                        if k.ends_with(&key) || key.ends_with(k) || k.ends_with(&resolved_key) {
                            Some(v)
                        } else {
                            None
                        }
                    })
                })
                .cloned()
                .unwrap_or_else(|| {
                    // Fallback: same directory stem.mjs under out next to us.
                    let stem = resolved
                        .file_stem()
                        .and_then(|s| s.to_str())
                        .unwrap_or("mod");
                    self.output_path
                        .parent()
                        .unwrap_or_else(|| Path::new("."))
                        .join(format!("{stem}.mjs"))
                });
            runtime_path::import_path_between(&self.output_path, &target)
        };

        match &imp.kind {
            ImportKind::Plain | ImportKind::Alias(_) => {
                let name = import_binding_name(imp).unwrap_or_else(|| "mod".into());
                Ok(format!(
                    "import * as {} from {};\n",
                    js_ident(&name),
                    js_string(&spec)
                ))
            }
            ImportKind::Named(items) => {
                // Types erase at runtime (§14 abstract / ADT type names).
                // Only constructors need ESM bindings.
                let mut names = Vec::new();
                for item in items {
                    match item {
                        ImportItem::Type(_) => {}
                        ImportItem::Ctor(n) => {
                            names.push(js_ident(&n.name));
                        }
                    }
                }
                if names.is_empty() {
                    return Ok(String::new());
                }
                Ok(format!(
                    "import {{ {} }} from {};\n",
                    names.join(", "),
                    js_string(&spec)
                ))
            }
        }
    }

    fn emit_extern(&self, ext: &ExternDecl) -> Result<String, EmitError> {
        let mut out = String::new();
        let mod_spec = &ext.module.value;
        // Bind each foreign name; rename is the Ono-side binding.
        let mut bindings = Vec::new();
        for f in &ext.fns {
            let foreign = &f.foreign_name.name;
            let local = f
                .rename
                .as_ref()
                .map(|r| r.name.as_str())
                .unwrap_or(foreign);
            if foreign == local {
                bindings.push(js_ident(local));
            } else {
                bindings.push(format!("{} as {}", js_ident(foreign), js_ident(local)));
            }
        }
        if !bindings.is_empty() {
            out.push_str(&format!(
                "import {{ {} }} from {};\n",
                bindings.join(", "),
                js_string(mod_spec)
            ));
        }
        Ok(out)
    }

    fn emit_adt(&self, adt: &TypeAdtDecl) -> String {
        let mut out = String::new();
        let multi = adt.ctors.len() > 1;
        let export = if adt.export { "export " } else { "" };
        for ctor in &adt.ctors {
            let name = js_ident(&ctor.name.name);
            match &ctor.kind {
                CtorKind::Nullary => {
                    // Always tag nullary ctors (including single-ctor ADTs) so
                    // match and host shims share one representation.
                    let _ = multi;
                    // Prelude already binds Some/None/Ok/Err/Overflow/DivisionByZero
                    // from __ono — re-export that binding instead of redeclaring.
                    if matches!(
                        ctor.name.name.as_str(),
                        "Some" | "None" | "Ok" | "Err" | "Overflow" | "DivisionByZero"
                    ) {
                        if adt.export {
                            out.push_str(&format!("export {{ {name} }};\n"));
                        }
                    } else {
                        out.push_str(&format!(
                            "{export}const {name} = __ono.nullaryCtor({});\n",
                            js_string(&ctor.name.name)
                        ));
                    }
                }
                CtorKind::Payload(_) => {
                    out.push_str(&format!(
                        "{export}function {name}(value) {{ return __ono.payloadCtor({}, value); }}\n",
                        js_string(&ctor.name.name)
                    ));
                }
                CtorKind::Shape(fields) => {
                    let params: Vec<String> =
                        fields.iter().map(|f| js_ident(&f.name.name)).collect();
                    let param_list = params.join(", ");
                    if multi {
                        let field_obj = fields
                            .iter()
                            .map(|f| {
                                let n = js_ident(&f.name.name);
                                format!("{n}: {n}")
                            })
                            .collect::<Vec<_>>()
                            .join(", ");
                        out.push_str(&format!(
                            "{export}function {name}({param_list}) {{ return __ono.shapeCtor({}, {{ {field_obj} }}); }}\n",
                            js_string(&ctor.name.name)
                        ));
                    } else {
                        // Tag-free single-ctor shape.
                        let field_obj = fields
                            .iter()
                            .map(|f| {
                                let n = js_ident(&f.name.name);
                                format!("{n}: {n}")
                            })
                            .collect::<Vec<_>>()
                            .join(", ");
                        out.push_str(&format!(
                            "{export}function {name}({param_list}) {{ return __ono.record({{ {field_obj} }}); }}\n"
                        ));
                    }
                }
            }
        }
        out.push('\n');
        out
    }

    fn emit_let_decl(&mut self, l: &LetDecl) -> String {
        let export = if l.export { "export " } else { "" };
        let name = js_ident(&l.name.name);
        let value = self.emit_expr(&l.value);
        format!("{export}const {name} = {value};\n\n")
    }

    fn emit_function(&mut self, f: &FunctionDecl) -> String {
        let export = if f.export { "export " } else { "" };
        let async_kw = if f.is_async { "async " } else { "" };
        // R-ARITH-OVERLOAD: same source name may emit as `add`, `add$1`, …
        let idx = *self.fn_overload_counts.get(&f.name.name).unwrap_or(&0);
        *self
            .fn_overload_counts
            .entry(f.name.name.clone())
            .or_insert(0) += 1;
        let name = if idx == 0 {
            js_ident(&f.name.name)
        } else {
            format!("{}${}", js_ident(&f.name.name), idx)
        };
        let params: Vec<String> = f.params.iter().map(|p| js_ident(&p.label.name)).collect();
        let param_list = params.join(", ");

        self.current_fn = Some(f.name.name.clone());
        self.current_params = f.params.iter().map(|p| p.label.name.clone()).collect();

        let use_loop = needs_tail_loop(&f.body, &f.name.name);
        let body_inner = if use_loop {
            self.emit_function_tail_loop_inner(&f.body)
        } else {
            self.emit_block_items_with_return(&f.body, true)
        };

        self.current_fn = None;
        self.current_params.clear();

        // Wrap in try/catch so `?` (via __ono.prop) can early-return Err.
        let body = format!(
            "{{\n  try {{\n{inner}  }} catch (__e) {{\n    if (__e && __e.__ono_prop) return __e.__ono_prop;\n    throw __e;\n  }}\n}}",
            inner = indent_block(&body_inner, 1)
        );

        format!("{export}{async_kw}function {name}({param_list}) {body}\n\n")
    }

    fn emit_function_tail_loop_inner(&mut self, body: &Block) -> String {
        self.in_tail_loop = true;
        let inner = self.emit_block_items_with_return(body, true);
        self.in_tail_loop = false;
        let mut out = String::from("while (true) {\n");
        for line in inner.lines() {
            out.push_str("  ");
            out.push_str(line);
            out.push('\n');
        }
        out.push_str("  break;\n}\n");
        out
    }

    /// Emit block items; if `as_return`, the last expression becomes `return`.
    ///
    /// Non-last `if` / `match` / `return` / `produce` must be statements. Emitting
    /// them as expressions wraps `return` in an IIFE (via `emit_if_expr`), so a
    /// base case like `if (done) { return acc }` inside a self-tail `while` never
    /// leaves the loop and spins at 100% CPU (`range` / `tail_sum`).
    fn emit_block_items_with_return(&mut self, body: &Block, as_return: bool) -> String {
        let mut out = String::new();
        let n = body.items.len();
        for (i, item) in body.items.iter().enumerate() {
            let is_last = i + 1 == n;
            match item {
                BlockItem::Let(bl) => {
                    out.push_str(&self.emit_block_let(bl));
                }
                BlockItem::Expr(e) => {
                    if is_last && as_return {
                        out.push_str(&self.emit_tail_position(e, true));
                    } else if is_block_control_stmt(e) {
                        // Preserve real `return`/`continue` (not expression-form).
                        out.push_str(&self.emit_tail_position(e, true));
                    } else {
                        let code = self.emit_expr(e);
                        out.push_str(&format!("  {code};\n"));
                    }
                }
            }
        }
        if n == 0 && as_return {
            out.push_str("  return undefined;\n");
        }
        out
    }

    fn emit_block_let(&mut self, bl: &crate::ast::BlockLet) -> String {
        let value = self.emit_expr(&bl.value);
        match &bl.lhs {
            LetLhs::Name(n) => {
                if n.name == "_" {
                    format!("  void ({value});
")
                } else {
                format!("  const {} = {value};\n", js_ident(&n.name))
                }
            }
            LetLhs::Record(rec) => {
                let tmp = self.fresh("rec");
                let mut out = format!("  const {tmp} = {value};\n");
                for f in &rec.fields {
                    match f {
                        crate::ast::RecordFieldPattern::Pun(n) => {
                            out.push_str(&format!(
                                "  const {} = {tmp}.{};\n",
                                js_ident(&n.name),
                                n.name
                            ));
                        }
                        crate::ast::RecordFieldPattern::Named { name, pattern } => {
                            let field = format!("{tmp}.{}", name.name);
                            for line in bind_pattern(&field, pattern) {
                                out.push_str("  ");
                                out.push_str(&line);
                                out.push('\n');
                            }
                        }
                    }
                }
                out
            }
            LetLhs::Ctor(ctor) => {
                let tmp = self.fresh("ctor");
                let mut out = format!("  const {tmp} = {value};\n");
                // Single-ctor shape destructure.
                for arg in &ctor.args {
                    match arg {
                        crate::ast::CtorPatternArg::Named { name, pattern } => {
                            let field = format!("{tmp}.{}", name.name);
                            for line in bind_pattern(&field, pattern) {
                                out.push_str("  ");
                                out.push_str(&line);
                                out.push('\n');
                            }
                        }
                        crate::ast::CtorPatternArg::Bare(p) => {
                            if let crate::ast::PatternKind::Binding(b) = &p.kind {
                                out.push_str(&format!(
                                    "  const {} = {tmp}.{b} !== undefined ? {tmp}.{b} : {tmp}.value;\n",
                                    js_ident(b)
                                ));
                            } else {
                                for line in bind_pattern(&tmp, p) {
                                    out.push_str("  ");
                                    out.push_str(&line);
                                    out.push('\n');
                                }
                            }
                        }
                    }
                }
                out
            }
        }
    }

    /// Emit expression in tail position of a function (return or continue).
    fn emit_tail_position(&mut self, expr: &Expr, do_return: bool) -> String {
        // Required-return form: `return self(...)` / `return match …` unwrap.
        if let ExprKind::Return(inner) = &expr.kind {
            return self.emit_tail_position(inner, do_return);
        }
        // `produce e` completes an expression block / match arm — JS `return` from
        // the enclosing IIFE or function (same emit as Ono `return` at this site).
        if let ExprKind::Produce(inner) = &expr.kind {
            return self.emit_tail_position(inner, do_return);
        }
        // Self-tail call in loop → rebind + continue.
        if self.in_tail_loop {
            if let Some(fn_name) = self.current_fn.clone() {
                if is_self_call(expr, &fn_name) {
                    return self.emit_self_tail_continue(expr);
                }
                // Tail if/match/block may contain self-tails.
                match &expr.kind {
                    ExprKind::Block(b) => {
                        return self.emit_block_items_with_return(b, true);
                    }
                    ExprKind::If(ifx) => {
                        return self.emit_if_as_stmts(ifx, true);
                    }
                    ExprKind::Match {
                        scrutinee, arms, ..
                    } => {
                        return self.emit_match_as_stmts(scrutinee, arms, true);
                    }
                    _ => {}
                }
            }
        } else {
            // Not in loop: still structure if/match/block as statements for return.
            match &expr.kind {
                ExprKind::Block(b) => {
                    return self.emit_block_items_with_return(b, true);
                }
                ExprKind::If(ifx) => {
                    return self.emit_if_as_stmts(ifx, true);
                }
                ExprKind::Match {
                    scrutinee, arms, ..
                } => {
                    return self.emit_match_as_stmts(scrutinee, arms, true);
                }
                _ => {}
            }
        }
        let code = self.emit_expr(expr);
        if do_return {
            format!("  return {code};\n")
        } else {
            format!("  {code};\n")
        }
    }

    fn emit_self_tail_continue(&mut self, expr: &Expr) -> String {
        let ExprKind::Call { args, .. } = &expr.kind else {
            return "  continue;\n".into();
        };
        // Evaluate args into temps, then rebind params (declaration order via protocol).
        let ordered = self.order_call_args(expr.span.start, args);
        let mut out = String::new();
        let mut tmps = Vec::new();
        for (i, a) in ordered.iter().enumerate() {
            let t = self.fresh(&format!("t{i}"));
            out.push_str(&format!("  const {t} = {a};\n"));
            tmps.push(t);
        }
        for (i, p) in self.current_params.iter().enumerate() {
            let pname = js_ident(p);
            if let Some(t) = tmps.get(i) {
                out.push_str(&format!("  {pname} = {t};\n"));
            }
        }
        // Params are const in JS — we need `let` for tail-loop params.
        // Handled by rewriting function params as let at loop start...
        // Actually we declared them as function params (const binding of
        // params in JS is reassignment-allowed for parameters!).
        // In JS, function parameters can be reassigned. Good.
        out.push_str("  continue;\n");
        out
    }

    fn emit_if_as_stmts(&mut self, ifx: &IfExpr, as_return: bool) -> String {
        let cond_raw = self.emit_expr(&ifx.cond);
        let cond = self.emit_to_bool_operand(&ifx.cond, &cond_raw);
        let mut out = format!("  if ({cond}) {{\n");
        out.push_str(&indent_block(
            &self.emit_block_items_with_return(&ifx.then, as_return),
            1,
        ));
        out.push_str("  }");
        match &ifx.else_ {
            None => out.push('\n'),
            Some(ElseBranch::Block(b)) => {
                out.push_str(" else {\n");
                out.push_str(&indent_block(
                    &self.emit_block_items_with_return(b, as_return),
                    1,
                ));
                out.push_str("  }\n");
            }
            Some(ElseBranch::If(inner)) => {
                out.push_str(" else {\n");
                out.push_str(&indent_block(&self.emit_if_as_stmts(inner, as_return), 1));
                out.push_str("  }\n");
            }
        }
        out
    }

    fn emit_match_as_stmts(
        &mut self,
        scrutinee: &Expr,
        arms: &[crate::ast::MatchArm],
        as_return: bool,
    ) -> String {
        let scrut = self.emit_expr(scrutinee);
        let tmp = self.fresh("m");
        let mut out = format!("  const {tmp} = {scrut};\n");
        for (i, arm) in arms.iter().enumerate() {
            let cond = match_condition(&tmp, &arm.pattern);
            let kw = if i == 0 { "if" } else { "else if" };
            let guard = if let Some(g) = &arm.guard {
                let ge = self.emit_expr(g);
                format!("({cond}) && ({ge})")
            } else {
                cond
            };
            out.push_str(&format!("  {kw} ({guard}) {{\n"));
            for line in bind_pattern(&tmp, &arm.pattern) {
                out.push_str("    ");
                out.push_str(&line);
                out.push('\n');
            }
            // Arm body in tail position.
            let body = self.emit_tail_position(&arm.body, as_return);
            out.push_str(&indent_block(&body, 1));
            out.push_str("  }");
            if i + 1 < arms.len() {
                out.push('\n');
            } else {
                out.push('\n');
            }
        }
        // Exhaustiveness is checked; still add fallback panic for safety.
        out.push_str("  else {\n    __ono.panic(\"non-exhaustive match\");\n  }\n");
        out
    }

    fn emit_expr(&mut self, expr: &Expr) -> String {
        let out = self.emit_expr_inner(expr);
        // R-JSX: String in a VNode child slot → Text payload at runtime.
        // Key by full span so `todo.title` does not collide with base `todo`.
        if self
            .vnode_string_coercions
            .contains(&(expr.span.start, expr.span.end))
        {
            format!("__ono.payloadCtor(\"Text\", ({out}))")
        } else {
            out
        }
    }

    fn emit_expr_inner(&mut self, expr: &Expr) -> String {
        match &expr.kind {
            ExprKind::Int(n) => n.to_string(),
            ExprKind::Float(f) => {
                if f.is_nan() {
                    "NaN".into()
                } else if *f == f64::INFINITY {
                    "Infinity".into()
                } else if *f == f64::NEG_INFINITY {
                    "-Infinity".into()
                } else {
                    let s = f.to_string();
                    if !s.contains('.') && !s.contains('e') && !s.contains('E') {
                        format!("{s}.0")
                    } else {
                        s
                    }
                }
            }
            ExprKind::Bool(true) => "true".into(),
            ExprKind::Bool(false) => "false".into(),
            // Distinct sentinel so Ok(void) is not confused with missing values.
            ExprKind::Void => "null".into(),
            ExprKind::Str(s) => js_string(s),
            ExprKind::Var(n) => {
                let id = js_ident(n);
                // R-FLOW-REFINE: path-narrowed payload uses — emit `.value`.
                if self
                    .payload_unwraps
                    .contains(&(expr.span.start, expr.span.end))
                {
                    format!("({id}).value")
                } else {
                    id
                }
            }
            ExprKind::CtorName(n) => {
                // Nullary prelude / module ctors used as values.
                js_ident(n)
            }
            ExprKind::Field { base, name } => {
                let access = format!("({}).{}", self.emit_expr(base), name.name);
                // R-FLOW-REFINE: payload-narrowed field use.
                if self
                    .payload_unwraps
                    .contains(&(expr.span.start, expr.span.end))
                {
                    format!("({access}).value")
                } else {
                    access
                }
            }
            ExprKind::Index { base, index } => {
                let access = self.emit_index(expr.span, base, index);
                if self
                    .payload_unwraps
                    .contains(&(expr.span.start, expr.span.end))
                {
                    format!("({access}).value")
                } else {
                    access
                }
            }
            ExprKind::OptField { base, name } => {
                // x?.f with Option flattening.
                let b = self.emit_expr(base);
                let tmp = self.fresh("of");
                // IIFE
                format!(
                    "(() => {{ const {tmp} = ({b}); if ({tmp} && {tmp}.tag === \"None\") return None; if (!{tmp} || {tmp}.tag !== \"Some\") return None; const __v = {tmp}.value.{}; return (__v && __v.tag === \"Some\") || (__v && __v.tag === \"None\") ? __v : Some(__v); }})()",
                    name.name
                )
            }
            ExprKind::Record(items) => {
                if items.is_empty()
                    && self
                        .empty_dict_lits
                        .contains(&(expr.span.start, expr.span.end))
                {
                    let alias = self.ensure_to_string_alias("std/ono/dict");
                    format!("{alias}.from(__ono.list([]))")
                } else {
                    self.emit_record(items)
                }
            }
            ExprKind::DictLit(entries) => {
                let key = (expr.span.start, expr.span.end);
                if self.dict_lit_as_dict.contains(&key) {
                    self.emit_dict_lit(entries)
                } else {
                    // Default: record with string-literal field names.
                    self.emit_dict_lit_as_record(entries)
                }
            }
            ExprKind::List(xs) => {
                let elems: Vec<String> = xs.iter().map(|e| self.emit_expr(e)).collect();
                format!("__ono.list([{}])", elems.join(", "))
            }
            ExprKind::Call { callee, args } => self.emit_call(expr.span.start, callee, args),
            ExprKind::Lambda { params, body } => self.emit_lambda(params, body),
            ExprKind::Block(b) => self.emit_block_expr(b),
            ExprKind::If(ifx) => self.emit_if_expr(ifx),
            ExprKind::Match {
                scrutinee, arms, ..
            } => self.emit_match_expr(scrutinee, arms),
            ExprKind::Binary { op, lhs, rhs } => self.emit_binary(expr.span, *op, lhs, rhs),
            ExprKind::Unary { op, operand } => self.emit_unary(expr.span, *op, operand),
            ExprKind::Pipe { op, subject, stage } => self.emit_pipe(*op, subject, stage),
            ExprKind::Propagate(inner) => self.emit_propagate(inner),
            ExprKind::Ternary {
                cond,
                then_branch,
                else_branch,
            } => {
                let c_raw = self.emit_expr(cond);
                let c = self.emit_to_bool_operand(cond, &c_raw);
                let t = self.emit_expr(then_branch);
                let e = self.emit_expr(else_branch);
                format!("(({c}) ? ({t}) : ({e}))")
            }
            ExprKind::Await(inner) => {
                // await yields Result (already Result-shaped from Task promise).
                format!("(await ({}))", self.emit_expr(inner))
            }
            ExprKind::Return(inner) => {
                // return as expression (Never) — use comma? Prefer IIFE throw-style.
                // In statement context this is handled; as expr:
                format!("(() => {{ return {}; }})()", self.emit_expr(inner))
            }
            ExprKind::Produce(inner) => {
                // Same JS as return when nested in IIFE/match; statement context prefers tail.
                format!("(() => {{ return {}; }})()", self.emit_expr(inner))
            }
            ExprKind::Panic(inner) => {
                format!("__ono.panic({})", self.emit_expr(inner))
            }
            ExprKind::Inspect(inner) => {
                format!("__ono.inspect({})", self.emit_expr(inner))
            }
            ExprKind::Template(t) => self.emit_template(t),
        }
    }

    /// `{ "a": 1, … }` typed as Dict → `dict.from([Entry…])` (R-DICT-LITERAL).
    fn emit_dict_lit(&mut self, entries: &[crate::ast::DictLitEntry]) -> String {
        let alias = self.ensure_to_string_alias("std/ono/dict");
        let mut parts = Vec::new();
        for e in entries {
            let k = self.emit_expr(&e.key);
            let v = self.emit_expr(&e.value);
            // Entry is a single-ctor shape: frozen `{ key, value }` (matches
            // both emitted `dict.ono` and runtime `dict.from` which reads
            // `.key` / `.value`).
            parts.push(format!("__ono.record({{ key: {k}, value: {v} }})"));
        }
        format!("{alias}.from(__ono.list([{}]))", parts.join(", "))
    }

    /// Untyped map braces → record (literal keys become property names).
    fn emit_dict_lit_as_record(&mut self, entries: &[crate::ast::DictLitEntry]) -> String {
        let mut fields = Vec::new();
        for e in entries {
            let key_js = match &e.key.kind {
                ExprKind::Str(s) => {
                    // Prefer bare ident when JS-safe; else quoted string key.
                    let id = js_ident(s);
                    if id == *s
                        && s.chars()
                            .next()
                            .is_some_and(|c| c.is_ascii_alphabetic() || c == '_')
                    {
                        id
                    } else {
                        js_string(s)
                    }
                }
                ExprKind::Int(n) => n.to_string(),
                ExprKind::Bool(true) => "true".into(),
                ExprKind::Bool(false) => "false".into(),
                _ => {
                    let k = self.emit_expr(&e.key);
                    let v = self.emit_expr(&e.value);
                    fields.push(format!("[{k}]: {v}"));
                    continue;
                }
            };
            let v = self.emit_expr(&e.value);
            fields.push(format!("{key_js}: {v}"));
        }
        format!("__ono.record({{ {} }})", fields.join(", "))
    }

    fn emit_index(&mut self, span: crate::diag::Span, base: &Expr, index: &Expr) -> String {
        let b = self.emit_expr(base);
        let i = self.emit_expr(index);
        let key = (span.start, span.end);
        match self.index_targets.get(&key) {
            Some(IndexTarget::RecordGet) => {
                let alias = self.ensure_to_string_alias("std/ono/record");
                format!("{alias}.get({b}, {i})")
            }
            Some(IndexTarget::DictGet { .. }) => {
                let alias = self.ensure_to_string_alias("std/ono/dict");
                format!("{alias}.get({b}, {i})")
            }
            None => {
                // Typecheck should always record a target; fall back to record get.
                let alias = self.ensure_to_string_alias("std/ono/record");
                format!("{alias}.get({b}, {i})")
            }
        }
    }

    fn emit_record(&mut self, items: &[RecordItem]) -> String {
        // Handle spreads: Object.assign then freeze.
        let mut has_spread = false;
        for it in items {
            if matches!(it, RecordItem::Spread(_)) {
                has_spread = true;
            }
        }
        if !has_spread {
            let fields: Vec<String> = items
                .iter()
                .filter_map(|it| match it {
                    RecordItem::Field { name, value } => {
                        Some(format!("{}: {}", name.name, self.emit_expr(value)))
                    }
                    RecordItem::Spread(_) => None,
                })
                .collect();
            return format!("__ono.record({{ {} }})", fields.join(", "));
        }
        let mut parts = Vec::new();
        parts.push("{}".into());
        for it in items {
            match it {
                RecordItem::Spread(e) => {
                    parts.push(self.emit_expr(e));
                }
                RecordItem::Field { name, value } => {
                    parts.push(format!("{{ {}: {} }}", name.name, self.emit_expr(value)));
                }
            }
        }
        format!("__ono.freeze(Object.assign({}))", parts.join(", "))
    }

    fn emit_call(&mut self, span_start: u32, callee: &Expr, args: &[Arg]) -> String {
        // Self-tail in loop is handled at statement level; here ordinary call.
        let cal = self.emit_expr(callee);
        let ordered = self.order_call_args(span_start, args);
        // Constructor spread: Object.assign base + overrides then ctor?
        // For shape update User(..u, active: false) — args contain Spread.
        let has_spread = args.iter().any(|a| matches!(a, Arg::Spread(_)));
        if has_spread {
            return self.emit_ctor_spread_call(callee, args);
        }
        format!("{cal}({})", ordered.join(", "))
    }

    fn emit_ctor_spread_call(&mut self, callee: &Expr, args: &[Arg]) -> String {
        // Build field object from spreads + labeled, then call ctor with positional
        // fields if we know shape; else Object.assign and pass as single?
        // Shape ctors take positional field values.
        let cal = self.emit_expr(callee);
        let mut assign_parts = vec!["{}".to_string()];
        let mut labeled_order: Vec<(String, String)> = Vec::new();
        for a in args {
            match a {
                Arg::Spread(e) => assign_parts.push(self.emit_expr(e)),
                Arg::Labeled { label, value } => {
                    let v = self.emit_expr(value);
                    assign_parts.push(format!("{{ {}: {} }}", label.name, v));
                    labeled_order.push((label.name.clone(), v));
                }
                Arg::Bare(e) => {
                    // Unusual with spread; include as value.
                    assign_parts.push(format!("{{ value: {} }}", self.emit_expr(e)));
                }
            }
        }
        let obj = format!("Object.assign({})", assign_parts.join(", "));
        // If callee is a known shape ctor name, extract fields in order.
        if let ExprKind::CtorName(name) = &callee.kind {
            if let Some(fields) = self.shape_fields.get(name).cloned() {
                let tmp = self.fresh("sp");
                let args_js: Vec<String> = fields.iter().map(|f| format!("{tmp}.{f}")).collect();
                return format!(
                    "(() => {{ const {tmp} = {obj}; return {cal}({}); }})()",
                    args_js.join(", ")
                );
            }
        }
        // Fallback: call with the object (won't match labeled shape but ok for dynamic).
        format!("{cal}({obj})")
    }

    /// Order call args to positional declaration order using CallProtocol.
    fn order_call_args(&mut self, span_start: u32, args: &[Arg]) -> Vec<String> {
        if let Some(proto) = self.protocols.get(&span_start) {
            return self.order_with_protocol(proto, args);
        }
        // No protocol: bare args in order; labeled as object? Use source order values.
        let mut out = Vec::new();
        for a in args {
            match a {
                Arg::Bare(e) | Arg::Labeled { value: e, .. } => {
                    out.push(self.emit_expr(e));
                }
                Arg::Spread(e) => out.push(self.emit_expr(e)),
            }
        }
        out
    }

    fn order_with_protocol(&mut self, proto: &CallProtocol, args: &[Arg]) -> Vec<String> {
        // Map label → expr source.
        let mut labeled: HashMap<String, &Expr> = HashMap::new();
        let mut bares: Vec<&Expr> = Vec::new();
        for a in args {
            match a {
                Arg::Labeled { label, value } => {
                    labeled.insert(label.name.clone(), value);
                }
                Arg::Bare(e) => {
                    // Pun: if expr is Var matching a label, treat as that label.
                    if let ExprKind::Var(n) = &e.kind {
                        if proto.labels.iter().any(|l| l == n) && !labeled.contains_key(n) {
                            labeled.insert(n.clone(), e);
                            continue;
                        }
                    }
                    bares.push(e);
                }
                Arg::Spread(_) => {}
            }
        }
        let mut out = Vec::new();
        let mut bare_i = 0;
        for label in &proto.labels {
            if let Some(e) = labeled.get(label) {
                out.push(self.emit_expr(e));
            } else if bare_i < bares.len() {
                out.push(self.emit_expr(bares[bare_i]));
                bare_i += 1;
            } else {
                out.push("undefined".into());
            }
        }
        out
    }

    fn emit_lambda(&mut self, params: &[LambdaParam], body: &Expr) -> String {
        // Lambdas clear tail-loop / current_fn for self-tail purposes.
        let saved_fn = self.current_fn.take();
        let saved_params = std::mem::take(&mut self.current_params);
        let saved_loop = self.in_tail_loop;
        self.in_tail_loop = false;

        let ps: Vec<String> = params.iter().map(|p| js_ident(&p.name.name)).collect();
        let result = match &body.kind {
            ExprKind::Block(b) => {
                let inner = self.emit_block_items_with_return(b, true);
                format!("({}) => {{\n{inner}}}", ps.join(", "))
            }
            _ => {
                let e = self.emit_expr(body);
                format!("({}) => ({e})", ps.join(", "))
            }
        };

        self.current_fn = saved_fn;
        self.current_params = saved_params;
        self.in_tail_loop = saved_loop;
        result
    }

    fn emit_block_expr(&mut self, b: &Block) -> String {
        let inner = self.emit_block_items_with_return(b, true);
        format!("(() => {{\n{inner}}})()")
    }

    fn emit_if_expr(&mut self, ifx: &IfExpr) -> String {
        // Prefer expression form when simple; else IIFE with statements.
        let cond_raw = self.emit_expr(&ifx.cond);
        let cond = self.emit_to_bool_operand(&ifx.cond, &cond_raw);
        let then_e = self.block_to_expr_code(&ifx.then);
        let else_e = match &ifx.else_ {
            None => "undefined".into(),
            Some(ElseBranch::Block(b)) => self.block_to_expr_code(b),
            Some(ElseBranch::If(inner)) => self.emit_if_expr(inner),
        };
        format!("(({cond}) ? ({then_e}) : ({else_e}))")
    }

    fn block_to_expr_code(&mut self, b: &Block) -> String {
        if b.items.len() == 1 {
            if let Some(BlockItem::Expr(e)) = b.items.first() {
                return self.emit_expr(e);
            }
        }
        let inner = self.emit_block_items_with_return(b, true);
        format!("(() => {{\n{inner}}})()")
    }

    fn emit_match_expr(&mut self, scrutinee: &Expr, arms: &[crate::ast::MatchArm]) -> String {
        let stmts = self.emit_match_as_stmts(scrutinee, arms, true);
        format!("(() => {{\n{stmts}}})()")
    }

    fn emit_binary(
        &mut self,
        span: crate::diag::Span,
        op: BinaryOp,
        lhs: &Expr,
        rhs: &Expr,
    ) -> String {
        let l = self.emit_expr(lhs);
        let r = self.emit_expr(rhs);
        let span_key = (span.start, span.end);
        // Type-directed overload (R-OP-OVERLOAD): user/local methods, or
        // language-scalar intrinsics (std/* / structural eq).
        if let Some(target) = self.arith_op_targets.get(&span_key) {
            let call = if target.local {
                let name = if target.overload_index == 0 {
                    target.method.clone()
                } else {
                    format!("{}${}", target.method, target.overload_index)
                };
                format!("{name}(({l}), ({r}))")
            } else if target.module_path.is_empty() {
                // Structural `eq` fallback for comparable ADTs/records.
                format!("__ono.eq(({l}), ({r}))")
            } else {
                // Std / user packages: call protocol exports (shim implementations).
                // Overload index selects mangled name (`add`, `add$1`, …).
                let name = if target.overload_index == 0 {
                    target.method.clone()
                } else {
                    format!("{}${}", target.method, target.overload_index)
                };
                let alias = self.ensure_to_string_alias(&target.module_path);
                format!("{alias}.{name}(({l}), ({r}))")
            };
            return if target.invert {
                format!("(!({call}))")
            } else {
                call
            };
        }
        match op {
            // Fallback when no target was recorded (should be rare after typecheck).
            BinaryOp::Add => {
                let d = self.arith_domain_arg(span.start);
                format!("__ono.numAdd(({l}), ({r}), {d})")
            }
            BinaryOp::Sub => {
                let d = self.arith_domain_arg(span.start);
                format!("__ono.numSub(({l}), ({r}), {d})")
            }
            BinaryOp::Mul => {
                let d = self.arith_domain_arg(span.start);
                format!("__ono.numMul(({l}), ({r}), {d})")
            }
            BinaryOp::Div => {
                let d = self.arith_domain_arg(span.start);
                format!("__ono.numDiv(({l}), ({r}), {d})")
            }
            BinaryOp::Rem => {
                let d = self.arith_domain_arg(span.start);
                format!("__ono.numRem(({l}), ({r}), {d})")
            }
            BinaryOp::Lt => format!("(({l}) < ({r}))"),
            BinaryOp::Le => format!("(({l}) <= ({r}))"),
            BinaryOp::Gt => format!("(({l}) > ({r}))"),
            BinaryOp::Ge => format!("(({l}) >= ({r}))"),
            BinaryOp::Eq => format!("__ono.eq(({l}), ({r}))"),
            BinaryOp::Ne => format!("(!__ono.eq(({l}), ({r})))"),
            BinaryOp::And => {
                let lb = self.emit_to_bool_operand(lhs, &l);
                let rb = self.emit_to_bool_operand(rhs, &r);
                format!("(({lb}) && ({rb}))")
            }
            BinaryOp::Or => {
                let lb = self.emit_to_bool_operand(lhs, &l);
                let rb = self.emit_to_bool_operand(rhs, &r);
                format!("(({lb}) || ({rb}))")
            }
            BinaryOp::Coalesce => {
                let t = self.fresh("c");
                format!(
                    "(() => {{ const {t} = ({l}); return ({t} && {t}.tag === \"Some\") ? {t}.value : ({r}); }})()"
                )
            }
        }
    }

    /// Wrap an already-emitted operand with `toBool` when required (R-TOBOOL).
    fn emit_to_bool_operand(&mut self, operand: &Expr, emitted: &str) -> String {
        let key = (operand.span.start, operand.span.end);
        let Some(target) = self.to_bool_targets.get(&key) else {
            return emitted.to_string();
        };
        if target.identity {
            return emitted.to_string();
        }
        let name = mangled_to_bool_name(target.overload_index);
        if target.local {
            return format!("{name}({emitted})");
        }
        let alias = self.ensure_to_string_alias(&target.module_path);
        format!("{alias}.{name}({emitted})")
    }

    fn emit_unary(&mut self, span: crate::diag::Span, op: UnaryOp, operand: &Expr) -> String {
        let e = self.emit_expr(operand);
        match op {
            UnaryOp::Not => {
                let b = self.emit_to_bool_operand(operand, &e);
                format!("(!({b}))")
            }
            UnaryOp::Neg => {
                let key = (span.start, span.end);
                if let Some(target) = self.arith_op_targets.get(&key) {
                    if target.local {
                        let name = if target.overload_index == 0 {
                            target.method.clone()
                        } else {
                            format!("{}${}", target.method, target.overload_index)
                        };
                        return format!("{name}({e})");
                    }
                    if !target.module_path.is_empty() {
                        let name = if target.overload_index == 0 {
                            target.method.clone()
                        } else {
                            format!("{}${}", target.method, target.overload_index)
                        };
                        let alias = self.ensure_to_string_alias(&target.module_path);
                        return format!("{alias}.{name}({e})");
                    }
                }
                // Literal `-n` — bare number, not Result.
                format!("(-({e}))")
            }
        }
    }

    fn emit_pipe(&mut self, op: PipeOp, subject: &Expr, stage: &Expr) -> String {
        match op {
            PipeOp::Pipe => {
                // subject |> f(...) → f(subject, ...) with first slot filled.
                self.emit_pipe_stage(subject, stage, false)
            }
            PipeOp::OptPipe => {
                // subject |?> f(...) — only under Some, with flattening.
                let s = self.emit_expr(subject);
                let t = self.fresh("op");
                let stage_call = self.emit_pipe_stage_on(&format!("{t}.value"), stage);
                format!(
                    "(() => {{ const {t} = ({s}); if (!{t} || {t}.tag !== \"Some\") return None; const __r = {stage_call}; return (__r && (__r.tag === \"Some\" || __r.tag === \"None\")) ? __r : Some(__r); }})()"
                )
            }
        }
    }

    fn emit_pipe_stage(&mut self, subject: &Expr, stage: &Expr, _opt: bool) -> String {
        let s = self.emit_expr(subject);
        self.emit_pipe_stage_on(&s, stage)
    }

    fn emit_pipe_stage_on(&mut self, subject_js: &str, stage: &Expr) -> String {
        match &stage.kind {
            ExprKind::Call { callee, args } => {
                let cal = self.emit_expr(callee);
                // Protocol for the stage call (span of stage).
                let mut ordered = if let Some(proto) = self.protocols.get(&stage.span.start) {
                    self.order_with_protocol(proto, args)
                } else {
                    args.iter()
                        .map(|a| match a {
                            Arg::Bare(e) | Arg::Labeled { value: e, .. } => self.emit_expr(e),
                            Arg::Spread(e) => self.emit_expr(e),
                        })
                        .collect::<Vec<_>>()
                };
                // Insert subject as first argument (pipe fills first).
                ordered.insert(0, subject_js.to_string());
                // If protocol exists, first slot might already be accounted —
                // pipe desugar fills first param; labeled args shouldn't include it.
                // When protocol ordered without the pipe subject, insert at 0 is correct.
                // When user wrote the first label, checker forbids — so insert is fine.
                // But order_with_protocol already filled all labels from args only;
                // first param should be subject. If ordered[0] was from a label that
                // is NOT the first param, we need to rebuild:
                if let Some(proto) = self.protocols.get(&stage.span.start) {
                    ordered = self.order_pipe_args(proto, subject_js, args);
                }
                format!("{cal}({})", ordered.join(", "))
            }
            ExprKind::Var(n) | ExprKind::CtorName(n) => {
                // Bare function value: call with subject.
                format!("{}({})", js_ident(n), subject_js)
            }
            ExprKind::Field { .. } => {
                format!("({})({})", self.emit_expr(stage), subject_js)
            }
            _ => {
                // General: stage is expression yielding function.
                format!("({})({})", self.emit_expr(stage), subject_js)
            }
        }
    }

    fn order_pipe_args(
        &mut self,
        proto: &CallProtocol,
        subject_js: &str,
        args: &[Arg],
    ) -> Vec<String> {
        let mut labeled: HashMap<String, &Expr> = HashMap::new();
        for a in args {
            match a {
                Arg::Labeled { label, value } => {
                    labeled.insert(label.name.clone(), value);
                }
                Arg::Bare(e) => {
                    if let ExprKind::Var(n) = &e.kind {
                        if proto.labels.iter().any(|l| l == n) {
                            labeled.insert(n.clone(), e);
                        }
                    }
                }
                Arg::Spread(_) => {}
            }
        }
        let mut out = Vec::new();
        for (i, label) in proto.labels.iter().enumerate() {
            if i == 0 && proto.pipe_fills_first {
                // Prefer subject unless label was explicitly provided.
                if let Some(e) = labeled.get(label) {
                    out.push(self.emit_expr(e));
                } else {
                    out.push(subject_js.to_string());
                }
            } else if let Some(e) = labeled.get(label) {
                out.push(self.emit_expr(e));
            } else {
                out.push("undefined".into());
            }
        }
        out
    }

    fn emit_propagate(&mut self, inner: &Expr) -> String {
        // try expr → __ono.prop(expr) throws {__ono_prop: Err} caught at function boundary.
        let e = self.emit_expr(inner);
        format!("__ono.prop({e})")
    }

    fn emit_template(&mut self, t: &crate::ast::Template) -> String {
        let mut parts = Vec::new();
        parts.push(js_string(&t.head.value));
        let mut holes = Vec::new();
        let untagged = t.tag.is_none();
        for (hole, text) in &t.rest {
            let raw = self.emit_expr(hole);
            let hole_js = if untagged {
                // R-TEMPLATE-TOSTRING: hole is `toString(of: value)` (overload-aware).
                if let Some(target) = self.template_to_strings.get(&hole.span.start) {
                    let name = mangled_to_string_name(target.overload_index);
                    if target.local {
                        format!("{name}({raw})")
                    } else {
                        let alias = self.ensure_to_string_alias(&target.module_path);
                        format!("{alias}.{name}({raw})")
                    }
                } else {
                    // Typecheck should have recorded every legal hole; identity
                    // only for residual Never / unsolved paths.
                    raw
                }
            } else {
                raw
            };
            holes.push(hole_js);
            parts.push(js_string(&text.value));
        }
        let parts_js = format!("__ono.list([{}])", parts.join(", "));
        let holes_js = format!("__ono.list([{}])", holes.join(", "));
        match &t.tag {
            None => format!("__template({parts_js}, {holes_js})"),
            Some(TemplateTag::Bare(n)) => {
                format!("{}({parts_js}, {holes_js})", js_ident(&n.name))
            }
            Some(TemplateTag::Qualified { module, name }) => {
                format!(
                    "{}.{}({parts_js}, {holes_js})",
                    js_ident(&module.name),
                    name.name
                )
            }
        }
    }
}

/// Resolve a non-stdlib import to a filesystem path (relative or platform lib).
fn resolve_user_import(importer: &Path, import_path: &str) -> PathBuf {
    let importer_key = crate::check::module_key_for(importer);
    let key = crate::check::resolve_import_path(&importer_key, import_path);
    PathBuf::from(key)
}

/// Map a resolved import key / written path to a runtime package id like `std/ono/list`.
fn std_package_key(resolved_key: &str, written_import: &str) -> Option<String> {
    if let Some(rest) = written_import.strip_prefix("ono:") {
        if !rest.is_empty() && !rest.contains('/') {
            return Some(format!("std/ono/{rest}"));
        }
    }
    if let Some(rest) = written_import.strip_prefix("web:") {
        if !rest.is_empty() && !rest.contains('/') {
            return Some(format!("std/web/{rest}"));
        }
    }
    if let Some(rest) = written_import.strip_prefix("nodejs:") {
        if !rest.is_empty() && !rest.contains('/') {
            return Some(format!("std/nodejs/{rest}"));
        }
    }
    if resolved_key.starts_with("std/") && !resolved_key.contains(".ono") {
        return Some(resolved_key.to_string());
    }
    // Absolute path under lib/std/{ono,nodejs,web}/…
    let path = Path::new(resolved_key);
    if path.extension().and_then(|s| s.to_str()) == Some("ono") {
        if let Some(rel) = crate::check::lib_relative_source(path) {
            let s = rel.to_string_lossy();
            if let Some(stem) = s.strip_suffix(".ono") {
                if stem.starts_with("std/") {
                    return Some(stem.to_string());
                }
            }
        }
    }
    None
}

fn indent_block(s: &str, levels: usize) -> String {
    let pad = "  ".repeat(levels);
    s.lines()
        .map(|line| {
            if line.is_empty() {
                String::new()
            } else {
                format!("{pad}{line}")
            }
        })
        .collect::<Vec<_>>()
        .join("\n")
        + if s.ends_with('\n') || s.is_empty() {
            ""
        } else {
            "\n"
        }
}
