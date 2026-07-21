use std::path::{Path, PathBuf};

use zed_extension_api::{self as zed, LanguageServerId, Result};

struct OnoExtension;

impl OnoExtension {
    /// Resolve the `ono` binary that provides `ono lsp`.
    ///
    /// Resolution order:
    /// 1. `ONO_LSP_PATH` env var (must point at an existing file)
    /// 2. `worktree.which("ono")` (worktree / shell PATH)
    /// 3. `$HOME/.cargo/bin/ono`
    /// 4. Walk up from the worktree root for `target/{release,debug}/ono`
    /// 5. `/usr/local/bin/ono`, `/opt/homebrew/bin/ono`
    ///
    /// No hard-coded monorepo absolute paths. Does not download binaries.
    fn language_server_binary_path(worktree: &zed::Worktree) -> Result<String> {
        if let Some(path) = env_ono_lsp_path() {
            return Ok(path);
        }

        if let Some(path) = worktree.which("ono") {
            return Ok(path);
        }

        for candidate in fallback_ono_paths(worktree) {
            if path_is_file(&candidate) {
                return Ok(candidate);
            }
        }

        Err(
            "ono binary not found. Install/build the Ono compiler, then either \
             put `ono` on PATH, set ONO_LSP_PATH to the binary, or open a worktree \
             under a repo that has `target/release/ono` or `target/debug/ono`. \
             Restart Zed. The language server is started as `ono lsp`."
                .into(),
        )
    }
}

impl zed::Extension for OnoExtension {
    fn new() -> Self {
        Self
    }

    fn language_server_command(
        &mut self,
        _language_server_id: &LanguageServerId,
        worktree: &zed::Worktree,
    ) -> Result<zed::Command> {
        Ok(zed::Command {
            command: Self::language_server_binary_path(worktree)?,
            args: vec!["lsp".into()],
            env: Default::default(),
        })
    }
}

zed::register_extension!(OnoExtension);

/// `ONO_LSP_PATH` override: only accepted when it names an existing file.
fn env_ono_lsp_path() -> Option<String> {
    let path = std::env::var("ONO_LSP_PATH").ok()?;
    if path.is_empty() {
        return None;
    }
    if path_is_file(&path) {
        Some(path)
    } else {
        None
    }
}

/// Fallback candidates after PATH / `which` miss.
///
/// Order: cargo install dir → walk-up monorepo builds → system bins.
fn fallback_ono_paths(worktree: &zed::Worktree) -> Vec<String> {
    let mut paths = Vec::new();

    if let Ok(home) = std::env::var("HOME") {
        if !home.is_empty() {
            paths.push(format!("{home}/.cargo/bin/ono"));
        }
    }

    paths.extend(walk_up_target_ono(worktree.root_path()));

    paths.push(String::from("/usr/local/bin/ono"));
    paths.push(String::from("/opt/homebrew/bin/ono"));

    paths
}

/// From `start`, walk ancestors looking for `target/release/ono` then
/// `target/debug/ono` at each level (release preferred at the same depth).
fn walk_up_target_ono(start: impl AsRef<str>) -> Vec<String> {
    let mut out = Vec::new();
    let mut dir = PathBuf::from(start.as_ref());

    // Cap depth so a pathological path cannot spin forever.
    for _ in 0..32 {
        out.push(
            dir.join("target")
                .join("release")
                .join("ono")
                .to_string_lossy()
                .into_owned(),
        );
        out.push(
            dir.join("target")
                .join("debug")
                .join("ono")
                .to_string_lossy()
                .into_owned(),
        );

        if !dir.pop() {
            break;
        }
    }

    out
}

fn path_is_file(path: &str) -> bool {
    Path::new(path).is_file()
}
