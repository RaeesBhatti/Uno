//! Link emitted Rust with the Ono native runtime via `rustc`.

use std::path::{Path, PathBuf};
use std::process::Command;

#[derive(Debug)]
pub struct NativeLinkError {
    message: String,
}

impl NativeLinkError {
    pub fn new(message: impl Into<String>) -> Self {
        NativeLinkError {
            message: message.into(),
        }
    }
}

impl std::fmt::Display for NativeLinkError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{}", self.message)
    }
}

impl std::error::Error for NativeLinkError {}

pub struct LinkInput<'a> {
    pub rs_source: &'a Path,
    pub output: &'a Path,
}

/// Resolve `lib/native` (must contain `rt_lib.rs`).
pub fn resolve_native_runtime_root() -> Result<PathBuf, NativeLinkError> {
    if let Ok(p) = std::env::var("ONO_NATIVE_RUNTIME") {
        let path = PathBuf::from(p);
        if path.join("rt_lib.rs").is_file() {
            return Ok(path);
        }
        return Err(NativeLinkError::new(format!(
            "ONO_NATIVE_RUNTIME does not contain rt_lib.rs: {}",
            path.display()
        )));
    }
    if let Some(lib) = crate::check::lib_root() {
        let native = lib.join("native");
        if native.join("rt_lib.rs").is_file() {
            return Ok(native);
        }
    }
    let manifest = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("lib/native");
    if manifest.join("rt_lib.rs").is_file() {
        return Ok(manifest);
    }
    Err(NativeLinkError::new(
        "cannot find native runtime (expected lib/native/rt_lib.rs; set ONO_NATIVE_RUNTIME)",
    ))
}

/// Path to `rt_lib.rs` for `#[path]` inclusion in generated programs.
pub fn resolve_rt_lib_path() -> Result<PathBuf, NativeLinkError> {
    let root = resolve_native_runtime_root()?;
    let p = root.join("rt_lib.rs");
    if p.is_file() {
        Ok(std::fs::canonicalize(&p).unwrap_or(p))
    } else {
        Err(NativeLinkError::new(format!(
            "missing {}",
            p.display()
        )))
    }
}

/// Compile a generated `.rs` program into a macOS binary with `rustc`.
pub fn link_macos_binary(input: LinkInput<'_>) -> Result<(), NativeLinkError> {
    // Ensure runtime tree is present (path inclusion resolves relative to rt_lib).
    let _rt = resolve_native_runtime_root()?;
    let rustc = std::env::var("ONO_RUSTC").unwrap_or_else(|_| "rustc".into());

    if !input.rs_source.is_file() {
        return Err(NativeLinkError::new(format!(
            "missing source {}",
            input.rs_source.display()
        )));
    }

    if let Some(parent) = input.output.parent() {
        std::fs::create_dir_all(parent).map_err(|e| {
            NativeLinkError::new(format!("cannot create {}: {e}", parent.display()))
        })?;
    }

    let mut cmd = Command::new(&rustc);
    cmd.arg("--edition")
        .arg("2021")
        .arg("-O")
        .arg("-o")
        .arg(input.output)
        .arg(input.rs_source);

    let output = cmd
        .output()
        .map_err(|e| NativeLinkError::new(format!("failed to spawn `{rustc}`: {e}")))?;
    if !output.status.success() {
        let stderr = String::from_utf8_lossy(&output.stderr);
        let stdout = String::from_utf8_lossy(&output.stdout);
        return Err(NativeLinkError::new(format!(
            "rustc failed (status {}):\n{stderr}{stdout}",
            output.status
        )));
    }

    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let meta = std::fs::metadata(input.output).map_err(|e| {
            NativeLinkError::new(format!("cannot stat {}: {e}", input.output.display()))
        })?;
        let mut perms = meta.permissions();
        perms.set_mode(perms.mode() | 0o755);
        let _ = std::fs::set_permissions(input.output, perms);
    }
    Ok(())
}
