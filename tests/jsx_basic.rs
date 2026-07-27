//! JSX parse + typecheck + HTML render smoke (R-JSX).

use std::ffi::OsString;
use std::path::PathBuf;
use std::process::Command;

fn run_cli(args: &[&str]) -> (i32, String, String) {
    let args: Vec<OsString> = args.iter().map(|s| OsString::from(*s)).collect();
    let mut out = Vec::new();
    let mut err = Vec::new();
    let code = ono::cli::run(ono::cli::CliInvocation {
        args: &args,
        io: ono::cli::CliIo {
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

#[test]
fn jsx_smoke_typechecks_and_renders() {
    let src = r#"
import "web:ui"
import { type Prop, Prop } from "web:ui"

export function main(): String {
  let tree = <div class="hi" data-x="1">{"Hello"}</div>
  return ui.renderHtml(node: tree)
}
"#;
    let path = std::env::temp_dir().join(format!("ono_jsx_smoke_{}.ono", std::process::id()));
    std::fs::write(&path, src).unwrap();
    let (code, stdout, stderr) = run_cli(&["check", path.to_str().unwrap()]);
    assert_eq!(
        code, 0,
        "jsx smoke must typecheck\nstdout: {stdout}\nstderr: {stderr}"
    );

    let out = std::env::temp_dir().join(format!("ono_jsx_out_{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&out);
    let (code, stdout, stderr) = run_cli(&[
        "build",
        path.to_str().unwrap(),
        "--out",
        out.to_str().unwrap(),
    ]);
    assert_eq!(
        code, 0,
        "jsx smoke must build\nstdout: {stdout}\nstderr: {stderr}"
    );

    let entry = out
        .read_dir()
        .unwrap()
        .filter_map(|e| e.ok())
        .map(|e| e.path())
        .find(|p| {
            p.extension().and_then(|x| x.to_str()) == Some("mjs")
                && p.parent() == Some(out.as_path())
        })
        .expect("entry mjs");

    let output = Command::new("node")
        .arg("-e")
        .arg(format!(
            "import * as m from {}; console.log(m.main());",
            serde_json::to_string(&format!("file://{}", entry.display())).unwrap()
        ))
        .output()
        .expect("node");
    let stdout = String::from_utf8_lossy(&output.stdout);
    assert!(
        output.status.success() && stdout.contains("<div") && stdout.contains("Hello"),
        "render failed status={:?}\nstdout={stdout}\nstderr={}",
        output.status,
        String::from_utf8_lossy(&output.stderr)
    );
}

#[test]
fn todo_example_typechecks() {
    let path = root().join("examples/todo/main.ono");
    let (code, stdout, stderr) = run_cli(&["check", path.to_str().unwrap()]);
    assert_eq!(
        code, 0,
        "todo example must typecheck\nstdout: {stdout}\nstderr: {stderr}"
    );
}
