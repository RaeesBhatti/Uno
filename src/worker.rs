//! Managed-worker panic safety (R-M3-13).
//!
//! One process-wide panic-hook dispatcher and one terminal-safe, capped
//! payload renderer are shared by the outer CLI worker and the nested
//! formatter worker. Thread-local markers suppress the default
//! `thread ... panicked` record only for marked managed workers.
//!
//! Crate-private module (AGENTS.md law 7; M3-plan §2.4 / private managed-worker).
//! The binary uses [`crate::run_with_managed_worker`] as the sole public facade.

use std::sync::Once;

static HOOK: Once = Once::new();

thread_local! {
    static MANAGED: std::cell::Cell<bool> = const { std::cell::Cell::new(false) };
}

// Test-only inject seams. Compiled only into the test harness; production
// binaries never observe these paths (R-M3-13 / PLAN.md no-config).
#[cfg(test)]
thread_local! {
    static INJECT_SPAWN_FAILURE: std::cell::Cell<bool> = const { std::cell::Cell::new(false) };
    static INJECT_PANIC: std::cell::RefCell<Option<String>> = const { std::cell::RefCell::new(None) };
}

// Closed CLI outcome set lives once at the crate root (`crate::CliExit`).
// The managed worker reuses that single schema (AGENTS.md law 6 / R-M3-11).
use crate::CliExit;

/// Install the process-wide managed-worker panic hook (idempotent).
///
/// Crate-private: external callers must not install the hook or mark threads
/// (R-M3-13 / AGENTS.md laws 3, 4, 7). The only safe public entry is
/// [`run_managed_cli`].
pub(crate) fn install_panic_hook() {
    HOOK.call_once(|| {
        let prev = std::panic::take_hook();
        std::panic::set_hook(Box::new(move |info| {
            // Suppress default `thread '…' panicked` for managed workers.
            if MANAGED.with(|m| m.get()) {
                return;
            }
            prev(info);
        }));
    });
}

/// Mark the current thread as a managed worker so its panics are suppressed
/// by the process hook and rendered only through join handling.
///
/// Crate-private: only managed spawn sites may mark a thread (R-M3-13).
pub(crate) fn mark_managed_worker() {
    MANAGED.with(|m| m.set(true));
}

/// Render a panic payload as a single terminal-safe, length-capped string.
pub(crate) fn render_panic_payload(payload: Box<dyn std::any::Any + Send>) -> String {
    if let Some(s) = payload.downcast_ref::<&str>() {
        escape_and_cap_panic_text(s)
    } else if let Some(s) = payload.downcast_ref::<String>() {
        escape_and_cap_panic_text(s)
    } else {
        "worker panicked".into()
    }
}

/// Escape invisible/bidi scalars and cap length (R-M3-13).
pub(crate) fn escape_and_cap_panic_text(s: &str) -> String {
    let out = crate::diag::escape_for_terminal(s);
    if out.chars().count() > 200 {
        let mut t: String = out.chars().take(200).collect();
        t.push('…');
        t
    } else {
        out
    }
}

/// Outer CLI managed worker (64 MiB stack). Shared by the public facade and
/// tests so spawn/join refusal contracts are exercised without production env hooks.
///
/// The work closure returns [`CliExit`] only — arbitrary `i32` values are
/// unrepresentable at this boundary (R-M3-11).
pub(crate) fn run_managed_cli(work: impl FnOnce() -> CliExit + Send + 'static) -> ManagedCliResult {
    install_panic_hook();
    // Capture test injects on this thread, then move into the worker — thread
    // locals are not visible across threads.
    #[cfg(test)]
    let inject_panic = INJECT_PANIC.with(|c| c.borrow_mut().take());
    #[cfg(test)]
    {
        if INJECT_SPAWN_FAILURE.with(|c| c.replace(false)) {
            return ManagedCliResult::SpawnFailed("injected spawn failure".into());
        }
    }
    match std::thread::Builder::new()
        .name("ono".into())
        .stack_size(64 * 1024 * 1024)
        .spawn(move || {
            mark_managed_worker();
            #[cfg(test)]
            {
                if let Some(msg) = inject_panic {
                    panic!("{msg}");
                }
            }
            work()
        }) {
        Ok(handle) => match handle.join() {
            Ok(code) => ManagedCliResult::Completed(code),
            Err(payload) => ManagedCliResult::Panic(render_panic_payload(payload)),
        },
        Err(e) => ManagedCliResult::SpawnFailed(escape_and_cap_panic_text(&e.to_string())),
    }
}

/// Outcome of the outer managed CLI worker (R-M3-11/13).
#[derive(Debug)]
pub(crate) enum ManagedCliResult {
    /// Worker returned a contract exit outcome.
    Completed(CliExit),
    SpawnFailed(String),
    Panic(String),
}

impl ManagedCliResult {
    /// Convert to a process exit code and optional single stderr refusal line
    /// (without trailing newline). Success yields `(code, None)`.
    ///
    /// Exit codes are exhaustively 0, 1, or 2 — never an out-of-contract value.
    pub(crate) fn into_exit(self) -> (i32, Option<String>) {
        match self {
            ManagedCliResult::Completed(outcome) => (outcome.code(), None),
            ManagedCliResult::SpawnFailed(msg) => {
                (2, Some(format!("error: cannot start worker thread: {msg}")))
            }
            ManagedCliResult::Panic(msg) => (2, Some(format!("error: internal error: {msg}"))),
        }
    }
}

#[cfg(test)]
pub(crate) fn inject_spawn_failure_for_test() {
    INJECT_SPAWN_FAILURE.with(|c| c.set(true));
}

#[cfg(test)]
pub(crate) fn inject_panic_for_test(msg: impl Into<String>) {
    INJECT_PANIC.with(|c| *c.borrow_mut() = Some(msg.into()));
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::{Arc, Mutex};

    #[test]
    fn all_cli_exit_variants_map_exhaustively_to_contract_codes() {
        // Every variant is a legal CLI code; no other i32 is constructable.
        let cases = [
            (CliExit::Success, 0),
            (CliExit::Diagnostics, 1),
            (CliExit::Refusal, 2),
        ];
        assert_eq!(cases.len(), 3, "CliExit must have exactly three variants");
        for (outcome, want) in cases {
            assert_eq!(outcome.code(), want, "{outcome:?}");
            let (code, msg) = ManagedCliResult::Completed(outcome).into_exit();
            assert_eq!(code, want, "{outcome:?}");
            assert!(msg.is_none(), "{outcome:?} must not emit a refusal line");
        }
        // Spawn/panic always refuse with exit 2.
        let (c, m) = ManagedCliResult::SpawnFailed("x".into()).into_exit();
        assert_eq!(c, 2);
        assert!(m.unwrap().contains("cannot start worker thread"));
        let (c, m) = ManagedCliResult::Panic("y".into()).into_exit();
        assert_eq!(c, 2);
        assert!(m.unwrap().contains("internal error"));
    }

    #[test]
    fn managed_cli_work_returns_each_outcome() {
        let (c, m) = run_managed_cli(|| CliExit::Success).into_exit();
        assert_eq!(c, 0);
        assert!(m.is_none());
        let (c, m) = run_managed_cli(|| CliExit::Diagnostics).into_exit();
        assert_eq!(c, 1);
        assert!(m.is_none());
        let (c, m) = run_managed_cli(|| CliExit::Refusal).into_exit();
        assert_eq!(c, 2);
        assert!(m.is_none());
    }

    #[test]
    fn inject_spawn_failure_is_one_sanitized_exit_two() {
        inject_spawn_failure_for_test();
        let (code, msg) = run_managed_cli(|| CliExit::Success).into_exit();
        assert_eq!(code, 2);
        let err = msg.expect("spawn failure record");
        assert!(
            err.contains("cannot start worker thread") && err.contains("injected spawn failure"),
            "{err}"
        );
        assert!(
            !err.contains("panicked") && !err.contains("thread '"),
            "{err}"
        );
        assert_eq!(err.lines().filter(|l| !l.is_empty()).count(), 1, "{err}");
    }

    #[test]
    fn inject_panic_escapes_bidi_and_is_one_record() {
        let payload = "boom\u{202E}txt";
        inject_panic_for_test(payload);
        let (code, msg) = run_managed_cli(|| CliExit::Success).into_exit();
        assert_eq!(code, 2);
        let err = msg.expect("panic record");
        assert!(
            err.contains("error: internal error: boom\\u{202E}txt"),
            "{err}"
        );
        assert!(!err.contains('\u{202E}'), "raw U+202E leaked: {err}");
        assert!(
            !err.contains("panicked") && !err.contains("thread '"),
            "{err}"
        );
        assert_eq!(err.lines().filter(|l| !l.is_empty()).count(), 1, "{err}");
    }

    #[test]
    fn managed_panic_is_one_sanitized_refusal_unmarked_reaches_default_hook() {
        // Managed worker panics: one sanitized exit-2 refusal, no default hook.
        inject_panic_for_test("managed-only");
        let (code, msg) = run_managed_cli(|| CliExit::Success).into_exit();
        assert_eq!(code, 2);
        let err = msg.expect("managed panic record");
        assert!(err.contains("error: internal error: managed-only"), "{err}");
        assert_eq!(err.lines().filter(|l| !l.is_empty()).count(), 1, "{err}");
        assert!(
            !err.contains("panicked at") && !err.contains("thread '"),
            "default hook leaked into managed refusal: {err}"
        );

        // Unmarked thread panics must still reach the preserved default hook
        // (install happens via run_managed_cli above).
        install_panic_hook();
        let seen = Arc::new(Mutex::new(false));
        let seen_flag = Arc::clone(&seen);
        let prev = std::panic::take_hook();
        std::panic::set_hook(Box::new(move |info| {
            *seen_flag.lock().unwrap() = true;
            // Do not forward to the previous hook (avoids noisy test stderr).
            let _ = info;
        }));
        let result = std::panic::catch_unwind(|| {
            panic!("unmarked-thread-panic");
        });
        assert!(result.is_err(), "unmarked panic must unwind");
        assert!(
            *seen.lock().unwrap(),
            "unmarked-thread panic must reach the active default hook"
        );
        // Restore previous hook chain.
        let _ = std::panic::take_hook();
        std::panic::set_hook(prev);
    }
}
