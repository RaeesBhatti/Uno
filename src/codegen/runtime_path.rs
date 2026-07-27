//! Runtime root resolution and copy into the build output directory (R-M6-2).
//!
//! Source layout: `lib/runtime/` next to `lib/std/{ono,nodejs,web}/`.
//! Build layout:  `out/runtime/` next to `out/std/{ono,nodejs,web}/`.
//! Hand-written shims use ordinary relative ESM (`../../runtime/ono_runtime.mjs`);
//! the compiler does not rewrite those imports — only preserves the layout.

use std::path::{Path, PathBuf};

/// Default `--out` directory for `ono build` (R-M6-3).
pub const DEFAULT_OUT_DIR: &str = "dist";

/// How emitted modules locate `runtime/` (copied under out, or absolute).
#[derive(Debug, Clone)]
pub struct RuntimeLayout {
    /// Absolute path to the source runtime tree (`lib/runtime`, …).
    pub source_root: PathBuf,
    /// Absolute path where runtime is available after build (`out/runtime`).
    pub out_runtime: PathBuf,
}

/// Resolve the compiler's bundled runtime directory (`lib/runtime`).
///
/// Order:
/// 1. `ONO_RUNTIME` when set and valid
/// 2. `CARGO_MANIFEST_DIR/lib/runtime` (dev / `cargo test`)
/// 3. Next to the executable: `lib/runtime`, `../lib/runtime`, `./runtime`
pub fn resolve_runtime_root() -> Result<PathBuf, String> {
    if let Ok(p) = std::env::var("ONO_RUNTIME") {
        let path = PathBuf::from(&p);
        if is_runtime_dir(&path) {
            return Ok(std::fs::canonicalize(&path).unwrap_or(path));
        }
        return Err(format!(
            "ONO_RUNTIME is set but is not a valid runtime root: {p}"
        ));
    }
    let manifest = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("lib/runtime");
    if is_runtime_dir(&manifest) {
        return Ok(std::fs::canonicalize(&manifest).unwrap_or(manifest));
    }
    if let Ok(exe) = std::env::current_exe() {
        if let Some(dir) = exe.parent() {
            for candidate in [
                dir.join("lib/runtime"),
                dir.join("../lib/runtime"),
                dir.join("../../lib/runtime"),
                dir.join("runtime"),
                dir.join("../runtime"),
            ] {
                if is_runtime_dir(&candidate) {
                    return Ok(std::fs::canonicalize(&candidate).unwrap_or(candidate));
                }
            }
        }
    }
    Err("cannot locate lib/runtime/; set ONO_RUNTIME or run from the workspace".into())
}

fn is_runtime_dir(path: &Path) -> bool {
    path.join("ono_runtime.mjs").is_file()
}

/// Copy the entire runtime tree into `out_dir/runtime`.
pub fn copy_runtime_into(out_dir: &Path, source_root: &Path) -> Result<PathBuf, String> {
    let dest = out_dir.join("runtime");
    copy_dir_all(source_root, &dest).map_err(|e| {
        format!(
            "cannot copy runtime from {} to {}: {e}",
            source_root.display(),
            dest.display()
        )
    })?;
    Ok(dest)
}

fn copy_dir_all(src: &Path, dst: &Path) -> std::io::Result<()> {
    std::fs::create_dir_all(dst)?;
    for entry in std::fs::read_dir(src)? {
        let entry = entry?;
        let ty = entry.file_type()?;
        let from = entry.path();
        let to = dst.join(entry.file_name());
        if ty.is_dir() {
            copy_dir_all(&from, &to)?;
        } else if ty.is_file() {
            std::fs::copy(&from, &to)?;
        }
    }
    Ok(())
}

/// Relative ESM import path from an emitted module file to a runtime module.
///
/// Used only for **compiler-emitted** imports. Hand-written shims use fixed
/// relative paths in source; they are not rewritten.
pub(crate) fn import_path_to_runtime(
    from_file: &Path,
    out_runtime: &Path,
    runtime_mod: &str,
) -> String {
    let from_dir = from_file.parent().unwrap_or_else(|| Path::new("."));
    let target = out_runtime.join(format!("{runtime_mod}.mjs"));
    let rel = pathdiff_relative(from_dir, &target);
    ensure_relative_prefix(&rel)
}

/// Relative ESM import between two user modules.
pub(crate) fn import_path_between(from_file: &Path, to_file: &Path) -> String {
    let from_dir = from_file.parent().unwrap_or_else(|| Path::new("."));
    let rel = pathdiff_relative(from_dir, to_file);
    ensure_relative_prefix(&rel)
}

fn ensure_relative_prefix(rel: &str) -> String {
    if rel.starts_with('.') || rel.starts_with('/') {
        rel.to_string()
    } else {
        format!("./{rel}")
    }
}

fn pathdiff_relative(from_dir: &Path, to: &Path) -> String {
    let from = std::fs::canonicalize(from_dir).unwrap_or_else(|_| from_dir.to_path_buf());
    let to = if to.exists() {
        std::fs::canonicalize(to).unwrap_or_else(|_| to.to_path_buf())
    } else if let (Some(parent), Some(name)) = (to.parent(), to.file_name()) {
        let parent = std::fs::canonicalize(parent).unwrap_or_else(|_| parent.to_path_buf());
        parent.join(name)
    } else {
        to.to_path_buf()
    };

    let from_comps: Vec<_> = from.components().collect();
    let to_comps: Vec<_> = to.components().collect();
    let mut i = 0;
    while i < from_comps.len() && i < to_comps.len() && from_comps[i] == to_comps[i] {
        i += 1;
    }
    let mut parts: Vec<String> = Vec::new();
    for _ in i..from_comps.len() {
        parts.push("..".into());
    }
    for c in &to_comps[i..] {
        parts.push(c.as_os_str().to_string_lossy().into_owned());
    }
    if parts.is_empty() {
        ".".into()
    } else {
        parts.join("/")
    }
}
