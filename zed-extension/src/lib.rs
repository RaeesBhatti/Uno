use std::path::{Path, PathBuf};

use zed_extension_api::{self as zed, LanguageServerId, Result};

struct UnoExtension;

impl UnoExtension {
    /// Resolve the selfhosted `uno` binary that provides `uno lsp`.
    ///
    /// Resolution order:
    /// 1. `UNO_LSP_PATH` env var (must point at an existing file)
    /// 2. `worktree.which("uno")` (worktree / shell PATH)
    /// 3. `$HOME/.local/bin/uno` (default `./tools/install.uno` prefix)
    /// 4. Walk up from the worktree root for `bin/uno`
    /// 5. `/usr/local/bin/uno`, `/opt/homebrew/bin/uno`
    ///
    /// Does not download binaries.
    fn language_server_binary_path(worktree: &zed::Worktree) -> Result<String> {
        if let Some(path) = env_uno_lsp_path() {
            return Ok(path);
        }

        if let Some(path) = worktree.which("uno") {
            return Ok(path);
        }

        for candidate in fallback_uno_paths(worktree) {
            if path_is_file(&candidate) {
                return Ok(candidate);
            }
        }

        Err(
            "uno binary not found. Build/install the selfhosted compiler, then either \
             put `uno` on PATH (`export PATH=\"$PWD/bin:$PATH\"`), run \
             `./tools/install.uno`, set UNO_LSP_PATH to the binary, or open the Uno \
             monorepo so `bin/uno` is found. Restart Zed. The language server is \
             started as `uno lsp`."
                .into(),
        )
    }
}

impl zed::Extension for UnoExtension {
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
            "UNO_STACK_SIZE".into(),
            std::env::var("UNO_STACK_SIZE").unwrap_or_else(|_| "268435456".into()),
        )];
        if let Ok(triple) = std::env::var("UNO_TARGET_TRIPLE") {
            if !triple.is_empty() {
                env.push(("UNO_TARGET_TRIPLE".into(), triple));
            }
        }
        Ok(zed::Command {
            command,
            args: vec!["lsp".into()],
            env,
        })
    }

    fn language_server_initialization_options(
        &mut self,
        _language_server_id: &LanguageServerId,
        worktree: &zed::Worktree,
    ) -> Result<Option<zed::serde_json::Value>> {
        // Proof roots are a project decision. Forward exactly the configured
        // initialization options; the Uno LSP validates an all-or-none
        // `unoProof` object and otherwise remains in ordinary language mode.
        let settings = zed::settings::LspSettings::for_worktree("uno", worktree)?;
        Ok(settings.initialization_options)
    }
}

zed::register_extension!(UnoExtension);

/// `UNO_LSP_PATH` override: only accepted when it names an existing file.
fn env_uno_lsp_path() -> Option<String> {
    let path = std::env::var("UNO_LSP_PATH").ok()?;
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
fn fallback_uno_paths(worktree: &zed::Worktree) -> Vec<String> {
    let mut paths = Vec::new();

    if let Ok(home) = std::env::var("HOME") {
        if !home.is_empty() {
            paths.push(format!("{home}/.local/bin/uno"));
        }
    }

    paths.extend(walk_up_workspace_uno(worktree.root_path()));

    paths.push(String::from("/usr/local/bin/uno"));
    paths.push(String::from("/opt/homebrew/bin/uno"));

    paths
}

/// From `start`, walk ancestors looking for the repository seed.
fn walk_up_workspace_uno(start: impl AsRef<str>) -> Vec<String> {
    let mut out = Vec::new();
    let mut dir = PathBuf::from(start.as_ref());

    // Cap depth so a pathological path cannot spin forever.
    for _ in 0..32 {
        out.push(dir.join("bin/uno").to_string_lossy().into_owned());
        if !dir.pop() {
            break;
        }
    }

    out
}

fn path_is_file(path: &str) -> bool {
    Path::new(path).is_file()
}
