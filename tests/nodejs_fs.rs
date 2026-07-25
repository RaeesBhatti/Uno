//! nodejs:fs platform package — entry + readText for static file serving.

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

fn tmp_out(label: &str) -> PathBuf {
    let p = PathBuf::from(env!("CARGO_TARGET_TMPDIR"))
        .join("nodejs_fs")
        .join(format!("{label}-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&p);
    std::fs::create_dir_all(&p).unwrap();
    p
}

#[test]
fn lib_nodejs_fs_typechecks() {
    let path = root().join("lib/nodejs/fs.ono");
    let (code, stdout, stderr) = run_cli(&["check", path.to_str().unwrap()]);
    assert_eq!(
        code, 0,
        "lib/nodejs/fs.ono must typecheck\nstdout: {stdout}\nstderr: {stderr}"
    );
}

#[test]
fn read_text_and_entry_roundtrip() {
    let src_dir = tmp_out("src");
    let public = src_dir.join("public");
    std::fs::create_dir_all(&public).unwrap();
    std::fs::write(public.join("hi.txt"), "fs-ok\n").unwrap();
    let demo_path = src_dir.join("main.ono");
    // Use absolute path for the file so cwd does not matter.
    let abs = public.join("hi.txt");
    let abs_s = abs.to_str().unwrap().replace('\\', "\\\\");
    std::fs::write(
        &demo_path,
        format!(
            r#"import "nodejs:fs"
import {{ File, Directory, Missing, NotFound }} from "nodejs:fs"
import "ono:log"

type Fail =
  | EntryFailed
  | EmptyFile
  | ReadFailed
  | BadBody
  | ExpectedFile
  | MissingPath

export function main(): Result<String, Fail> {{
  return match fs.entry(path: "{abs_s}") {{
    Err(e) => {{
      discard e
      produce Err(EntryFailed)
    }},
    Ok(ent) => match ent {{
      File(size) => {{
        produce if (size < 1) {{
          produce Err(EmptyFile)
        }} else {{
          produce match fs.readText(path: "{abs_s}") {{
            Err(e) => {{
              discard e
              produce Err(ReadFailed)
            }},
            Ok(body) => {{
              produce if (body == "fs-ok\n") {{
                log.info(message: "fs read ok")
                produce Ok("ok")
              }} else {{
                produce Err(BadBody)
              }}
            }},
          }}
        }}
      }},
      Directory => Err(ExpectedFile),
      Missing => Err(MissingPath),
    }},
  }}
}}
"#
        ),
    )
    .unwrap();

    let out = tmp_out("build");
    let (code, stdout, stderr) = run_cli(&[
        "build",
        demo_path.to_str().unwrap(),
        "--out",
        out.to_str().unwrap(),
    ]);
    assert_eq!(
        code, 0,
        "fs demo build failed\nstdout: {stdout}\nstderr: {stderr}"
    );
    assert!(out.join("nodejs/fs.mjs").is_file());
    assert!(out.join("nodejs/fs_shim.mjs").is_file());

    let run_main = root().join("lib/runtime/run_main.mjs");
    let status = Command::new("node")
        .arg(&run_main)
        .arg(out.join("main.mjs"))
        .status()
        .unwrap();
    assert!(status.success(), "node run of fs demo failed");
}
