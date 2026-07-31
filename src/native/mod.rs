//! Native macOS backend: emit Rust, link with `rustc`, produce a Mach-O binary.
//!
//! Target policy: only `ono:`, `native:`, and `file:` imports. `web:` and
//! `nodejs:` are refused at build time (E0503).

mod emit;
mod link;
mod match_emit;
mod shims;

use std::path::{Path, PathBuf};

use crate::diag::{Code, Diagnostic, Span};

pub use emit::{NativeBuildModule, NativeEmitError};

/// Build product for `ono build --target native`.
#[derive(Debug)]
pub struct NativeBuildOutput {
    pub binary: PathBuf,
    pub rs_source: PathBuf,
    pub out_dir: PathBuf,
}

/// One typechecked module ready for native emit.
pub struct NativeBuildInput<'a> {
    pub out_dir: &'a Path,
    /// Preferred binary basename (entry stem).
    pub binary_name: &'a str,
    pub modules: Vec<NativeBuildModule<'a>>,
    /// path_key of the entry module that exports `main`.
    pub entry_module: &'a str,
}

/// Refuse host-only schemes on the native target.
pub fn reject_non_portable_imports(
    module_path: &str,
    imports: &[(String, Span)],
) -> Vec<Diagnostic> {
    let mut out = Vec::new();
    for (path, span) in imports {
        let scheme = path.split_once(':').map(|(s, _)| s);
        match scheme {
            Some("web") | Some("nodejs") => {
                out.push(Diagnostic {
                    code: Code::E0503,
                    span: *span,
                    message: format!(
                        "native target cannot import `{path}` (only `ono:`, `native:`, and `file:`)"
                    ),
                    hint: Some(
                        "use `ono:` for portable libraries, `native:` for host I/O, or build with `--target js`"
                            .into(),
                    ),
                });
            }
            Some("ono") | Some("native") | Some("file") => {}
            Some(other) => {
                out.push(Diagnostic {
                    code: Code::E0503,
                    span: *span,
                    message: format!("native target rejects import scheme `{other}:`"),
                    hint: Some("allowed schemes: `ono:`, `native:`, `file:`".into()),
                });
            }
            None => {
                out.push(Diagnostic {
                    code: Code::E0503,
                    span: *span,
                    message: format!("native target rejects bare import `{path}`"),
                    hint: Some("imports must use a scheme".into()),
                });
            }
        }
        let _ = module_path;
    }
    out
}

/// Emit Rust for the program and link a macOS binary. Does not typecheck.
pub fn build_native_program(
    input: NativeBuildInput<'_>,
) -> Result<NativeBuildOutput, NativeEmitError> {
    let out_dir = input.out_dir.to_path_buf();
    std::fs::create_dir_all(&out_dir).map_err(|e| {
        NativeEmitError::new(format!("cannot create out dir {}: {e}", out_dir.display()))
    })?;

    let rs_path = out_dir.join(format!("{}.rs", input.binary_name));
    let bin_path = out_dir.join(input.binary_name);

    let rt_lib = link::resolve_rt_lib_path().map_err(|e| NativeEmitError::new(e.to_string()))?;

    let rs_source = emit::emit_program(emit::EmitProgramInput {
        modules: &input.modules,
        entry_module: input.entry_module,
        runtime_rt_lib: &rt_lib,
    })?;

    std::fs::write(&rs_path, rs_source.as_bytes())
        .map_err(|e| NativeEmitError::new(format!("cannot write {}: {e}", rs_path.display())))?;

    link::link_macos_binary(link::LinkInput {
        rs_source: &rs_path,
        output: &bin_path,
    })
    .map_err(|e| NativeEmitError::new(e.to_string()))?;

    Ok(NativeBuildOutput {
        binary: bin_path,
        rs_source: rs_path,
        out_dir,
    })
}
