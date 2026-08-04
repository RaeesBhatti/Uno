use std::path::{Path, PathBuf};

use zed_extension_api::{self as zed, LanguageServerId, Result};

struct OnoExtension;

impl OnoExtension {
    /// Resolve the selfhosted `ono` binary that provides `ono lsp`.
    ///
    /// Resolution order:
    /// 1. `ONO_LSP_PATH` env var (must point at an existing file)
    /// 2. `worktree.which("ono")` (worktree / shell PATH)
    /// 3. `$HOME/.local/bin/ono` (default `./tools/install.ono` prefix)
    /// 4. Walk up from the worktree root for `bin/ono`
    /// 5. `/usr/local/bin/ono`, `/opt/homebrew/bin/ono`
    ///
    /// Does not download binaries.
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
            "ono binary not found. Build/install the selfhosted compiler, then either \
             put `ono` on PATH (`export PATH=\"$PWD/bin:$PATH\"`), run \
             `./tools/install.ono`, set ONO_LSP_PATH to the binary, or open the Ono \
             monorepo so `bin/ono` is found. Restart Zed. The language server is \
             started as `ono lsp`."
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
        let command = Self::language_server_binary_path(worktree)?;
        // Large stack helps selfhost check on bigger buffers; harmless if unused.
        let mut env = vec![(
            "ONO_STACK_SIZE".into(),
            std::env::var("ONO_STACK_SIZE").unwrap_or_else(|_| "268435456".into()),
        )];
        if let Ok(triple) = std::env::var("ONO_TARGET_TRIPLE") {
            if !triple.is_empty() {
                env.push(("ONO_TARGET_TRIPLE".into(), triple));
            }
        }
        Ok(zed::Command {
            command,
            args: vec!["lsp".into()],
            env,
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
fn fallback_ono_paths(worktree: &zed::Worktree) -> Vec<String> {
    let mut paths = Vec::new();

    if let Ok(home) = std::env::var("HOME") {
        if !home.is_empty() {
            paths.push(format!("{home}/.local/bin/ono"));
        }
    }

    paths.extend(walk_up_workspace_ono(worktree.root_path()));

    paths.push(String::from("/usr/local/bin/ono"));
    paths.push(String::from("/opt/homebrew/bin/ono"));

    paths
}

/// From `start`, walk ancestors looking for the repository seed.
fn walk_up_workspace_ono(start: impl AsRef<str>) -> Vec<String> {
    let mut out = Vec::new();
    let mut dir = PathBuf::from(start.as_ref());

    // Cap depth so a pathological path cannot spin forever.
    for _ in 0..32 {
        out.push(dir.join("bin/ono").to_string_lossy().into_owned());
        if !dir.pop() {
            break;
        }
    }

    out
}

fn path_is_file(path: &str) -> bool {
    Path::new(path).is_file()
}
