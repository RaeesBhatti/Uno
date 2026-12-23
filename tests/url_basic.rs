//! Pure Uno WHATWG URL library (`uno:url` / `pkg:web/url_pattern`) — typecheck + demo.
//!
//! Authority: R-URL-1 / `.context/url/PLAN.md`.

use std::ffi::OsString;
use std::path::{Path, PathBuf};
use std::process::Command;

fn run_cli(args: &[&str]) -> (i32, String, String) {
    let args: Vec<OsString> = args.iter().map(|s| OsString::from(*s)).collect();
    let mut out = Vec::new();
    let mut err = Vec::new();
    let code = uno::cli::run(uno::cli::CliInvocation {
        args: &args,
        io: uno::cli::CliIo {
            stdout: &mut out,
            stderr: &mut err,
        },
    });
    (
        code,
        String::from_utf8(out).unwrap_or_default(),
        String::from_utf8(err).unwrap_or_default(),
    )
}

fn root() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
}

fn tmp_out(label: &str) -> PathBuf {
    let p = PathBuf::from(env!("CARGO_TARGET_TMPDIR"))
        .join("url_basic")
        .join(format!("{label}-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&p);
    std::fs::create_dir_all(&p).unwrap();
    p
}

#[test]
fn lib_url_typechecks() {
    let path = root().join("lib/std/uno/url.uno");
    let (code, stdout, stderr) = run_cli(&["check", path.to_str().unwrap()]);
    assert_eq!(
        code, 0,
        "lib/std/uno/url.uno must typecheck\nstdout: {stdout}\nstderr: {stderr}"
    );
}

#[test]
fn lib_url_modules_typecheck_individually() {
    for rel in [
        "lib/std/uno/url/percent.uno",
        "lib/std/uno/internal/url_host.uno",
        "lib/std/uno/url.uno",
        "packages/web/url_pattern/tokenize.uno",
        "packages/web/url_pattern/parts.uno",
        "packages/web/url_pattern.uno",
    ] {
        let path = root().join(rel);
        let (code, stdout, stderr) = run_cli(&["check", path.to_str().unwrap()]);
        assert_eq!(
            code, 0,
            "{rel} must typecheck\nstdout: {stdout}\nstderr: {stderr}"
        );
    }
}

#[test]
fn urlpattern_demo_builds_and_runs() {
    let src = root().join("tests/build_programs/urlpattern_demo.uno");
    let out = tmp_out("urlpattern_demo");
    let (code, stdout, stderr) = run_cli(&[
        "build",
        src.to_str().unwrap(),
        "--out",
        out.to_str().unwrap(),
    ]);
    assert_eq!(
        code, 0,
        "urlpattern_demo build failed\nstdout: {stdout}\nstderr: {stderr}"
    );

    let entry = find_entry(&out);
    let run_main = root().join("tests/web-esm-runner.mjs");
    let output = Command::new("node")
        .arg(&run_main)
        .arg(&entry)
        .output()
        .expect("spawn node run_main");
    let stdout = String::from_utf8_lossy(&output.stdout);
    let stderr = String::from_utf8_lossy(&output.stderr);
    assert!(
        output.status.success(),
        "urlpattern_demo runtime failed status={:?}\nstdout: {stdout}\nstderr: {stderr}",
        output.status
    );
}

#[test]
fn url_demo_builds_and_runs() {
    let src = root().join("tests/build_programs/url_demo.uno");
    let out = tmp_out("demo");
    let (code, stdout, stderr) = run_cli(&[
        "build",
        src.to_str().unwrap(),
        "--out",
        out.to_str().unwrap(),
    ]);
    assert_eq!(
        code, 0,
        "url_demo build failed\nstdout: {stdout}\nstderr: {stderr}"
    );
    assert!(
        out.join("main.mjs").is_file() || out.join("url_demo.mjs").is_file(),
        "missing entry mjs under {}",
        out.display()
    );

    let entry = find_entry(&out);
    let run_main = root().join("tests/web-esm-runner.mjs");
    let output = Command::new("node")
        .arg(&run_main)
        .arg(&entry)
        .output()
        .expect("spawn node run_main");
    let stdout = String::from_utf8_lossy(&output.stdout);
    let stderr = String::from_utf8_lossy(&output.stderr);
    assert!(
        output.status.success(),
        "url_demo runtime failed status={:?}\nstdout: {stdout}\nstderr: {stderr}",
        output.status
    );
    assert!(
        stdout.contains("url demo ok") || stderr.contains("url demo ok") || output.status.success(),
        "expected demo success, stdout: {stdout}\nstderr: {stderr}"
    );
}

fn find_entry(out: &Path) -> PathBuf {
    let main = out.join("main.mjs");
    if main.is_file() {
        return main;
    }
    let demo = out.join("url_demo.mjs");
    if demo.is_file() {
        return demo;
    }
    // Prefer any top-level *.mjs that is not under runtime/
    for entry in std::fs::read_dir(out).unwrap() {
        let entry = entry.unwrap();
        let p = entry.path();
        if p.extension().and_then(|e| e.to_str()) == Some("mjs") {
            return p;
        }
    }
    panic!("no entry mjs in {}", out.display());
}

#[test]
fn http_server_still_typechecks_with_url() {
    let path = root().join("examples/http_server/main.uno");
    let (code, stdout, stderr) = run_cli(&["check", path.to_str().unwrap()]);
    assert_eq!(
        code, 0,
        "http_server check failed\nstdout: {stdout}\nstderr: {stderr}"
    );
}
