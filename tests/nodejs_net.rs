//! nodejs/net platform package — real TCP round-trip after `ono build`.
//!
//! Authority: R-NODEJS-1 / `.context/ono-nodejs-net/COORDINATION.md`.
//! Builds `lib/nodejs/net.ono` (via the echo example graph) and exercises
//! listen / onData / write / end / close over a real localhost socket.

use std::ffi::OsString;
use std::path::{Path, PathBuf};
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
        .join("nodejs_net")
        .join(format!("{label}-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&p);
    std::fs::create_dir_all(&p).unwrap();
    p
}

#[test]
fn lib_nodejs_net_typechecks() {
    let path = root().join("lib/nodejs/net.ono");
    let (code, stdout, stderr) = run_cli(&["check", path.to_str().unwrap()]);
    assert_eq!(
        code, 0,
        "lib/nodejs/net.ono must typecheck\nstdout: {stdout}\nstderr: {stderr}"
    );
}

#[test]
fn echo_server_builds_with_nested_net_and_shim() {
    let src = root().join("examples/echo_server/main.ono");
    let out = tmp_out("echo-build");
    let (code, stdout, stderr) = run_cli(&[
        "build",
        src.to_str().unwrap(),
        "--out",
        out.to_str().unwrap(),
    ]);
    assert_eq!(
        code, 0,
        "echo_server build failed\nstdout: {stdout}\nstderr: {stderr}"
    );
    assert!(
        out.join("main.mjs").is_file(),
        "missing entry {}",
        out.join("main.mjs").display()
    );
    assert!(
        out.join("nodejs/net.mjs").is_file(),
        "platform module must nest under out/nodejs/net.mjs"
    );
    assert!(
        out.join("nodejs/net_shim.mjs").is_file(),
        "sibling shim net_shim.mjs must be copied next to emitted net.mjs"
    );
    // Emitted product must not be overwritten by a same-named source mjs.
    let emitted = std::fs::read_to_string(out.join("nodejs/net.mjs")).unwrap();
    assert!(
        emitted.contains("rawListen") || emitted.contains("net_shim"),
        "emitted net.mjs should be Ono wrappers, got:\n{emitted}"
    );
}

#[test]
fn nodejs_net_tcp_echo_roundtrip() {
    let src = root().join("examples/echo_server/main.ono");
    let out = tmp_out("tcp-rt");
    let (code, stdout, stderr) = run_cli(&[
        "build",
        src.to_str().unwrap(),
        "--out",
        out.to_str().unwrap(),
    ]);
    assert_eq!(
        code, 0,
        "build failed\nstdout: {stdout}\nstderr: {stderr}"
    );

    let net_mjs = out.join("nodejs/net.mjs");
    assert!(net_mjs.is_file(), "missing {}", net_mjs.display());

    // Drive the emitted package from Node: real TCP, port 0, echo once, close.
    let driver = out.join("_tcp_roundtrip.mjs");
    let net_url = path_to_file_url(&net_mjs);
    std::fs::write(
        &driver,
        format!(
            r#"
import net from "node:net";
import * as onoNet from {net_url:?};

const payload = "hello-ono-net";

const listenResult = onoNet.listen(0, (conn) => {{
  onoNet.onData(conn, (chunk) => {{
    const w = onoNet.write(conn, chunk);
    if (!w || w.tag !== "Ok") {{
      console.error("write failed", w);
      process.exit(1);
    }}
    onoNet.end(conn);
  }});
}});

if (!listenResult || listenResult.tag !== "Ok") {{
  console.error("listen failed", listenResult);
  process.exit(1);
}}

const listener = listenResult.value;
// port:0 binds asynchronously; wait for the listening event before port().
await new Promise((resolve, reject) => {{
  if (listener.listening) resolve();
  else listener.once("listening", resolve);
  listener.once("error", reject);
  setTimeout(() => reject(new Error("listen timeout")), 5000);
}});
const port = onoNet.port(listener);
if (typeof port !== "number" || port <= 0) {{
  console.error("bad port", port);
  process.exit(1);
}}

await new Promise((resolve, reject) => {{
  const client = net.createConnection({{ port, host: "127.0.0.1" }}, () => {{
    client.write(payload);
  }});
  let got = "";
  client.setEncoding("utf8");
  client.on("data", (c) => {{ got += c; }});
  client.on("end", () => {{
    if (got !== payload) {{
      reject(new Error(`echo mismatch: got ${{JSON.stringify(got)}}`));
      return;
    }}
    resolve();
  }});
  client.on("error", reject);
  setTimeout(() => reject(new Error("timeout")), 5000);
}});

onoNet.close(listener);
console.log("ok", port);
process.exit(0);
"#
        ),
    )
    .unwrap();

    let output = Command::new("node")
        .arg(&driver)
        .output()
        .expect("spawn node");
    let stdout = String::from_utf8_lossy(&output.stdout);
    let stderr = String::from_utf8_lossy(&output.stderr);
    assert!(
        output.status.success(),
        "TCP round-trip failed status={:?}\nstdout: {stdout}\nstderr: {stderr}",
        output.status
    );
    assert!(
        stdout.contains("ok"),
        "expected ok line, stdout: {stdout}"
    );
}

/// `file://` URL for a path so Node can import from an absolute location.
fn path_to_file_url(path: &Path) -> String {
    let abs = std::fs::canonicalize(path).unwrap_or_else(|_| path.to_path_buf());
    let s = abs.to_string_lossy();
    if s.starts_with('/') {
        format!("file://{s}")
    } else {
        // Windows-style fallback (unused on aarch64-apple-darwin host).
        format!("file:///{}", s.replace('\\', "/"))
    }
}

#[test]
fn nodejs_net_pull_read_roundtrip() {
    let src = root().join("examples/echo_server/main.ono");
    let out = tmp_out("pull-read");
    let (code, stdout, stderr) = run_cli(&[
        "build",
        src.to_str().unwrap(),
        "--out",
        out.to_str().unwrap(),
    ]);
    assert_eq!(
        code, 0,
        "build failed\nstdout: {stdout}\nstderr: {stderr}"
    );

    let net_mjs = out.join("nodejs/net.mjs");
    let driver = out.join("_pull_read_roundtrip.mjs");
    let net_url = path_to_file_url(&net_mjs);
    std::fs::write(
        &driver,
        format!(
            r#"
import net from "node:net";
import * as onoNet from {net_url:?};

const payload = "pull-read-chunk";

const listenResult = onoNet.listen(0, async (conn) => {{
  const r = await onoNet.read(conn, 65536);
  if (!r || r.tag !== "Ok") {{
    console.error("read failed", r);
    process.exit(1);
  }}
  if (!r.value || r.value.tag !== "Some" || r.value.value !== payload) {{
    console.error("unexpected chunk", r.value);
    process.exit(1);
  }}
  const w = onoNet.write(conn, r.value.value);
  if (!w || w.tag !== "Ok") {{
    console.error("write failed", w);
    process.exit(1);
  }}
  onoNet.end(conn);
}});

if (!listenResult || listenResult.tag !== "Ok") {{
  console.error("listen failed", listenResult);
  process.exit(1);
}}

const listener = listenResult.value;
await new Promise((resolve, reject) => {{
  if (listener.listening) resolve();
  else listener.once("listening", resolve);
  listener.once("error", reject);
  setTimeout(() => reject(new Error("listen timeout")), 5000);
}});
const port = onoNet.port(listener);

await new Promise((resolve, reject) => {{
  const client = net.createConnection({{ port, host: "127.0.0.1" }}, () => {{
    client.write(payload);
  }});
  let got = "";
  client.setEncoding("utf8");
  client.on("data", (c) => {{ got += c; }});
  client.on("end", () => {{
    if (got !== payload) {{
      reject(new Error(`echo mismatch: got ${{JSON.stringify(got)}}`));
      return;
    }}
    resolve();
  }});
  client.on("error", reject);
  setTimeout(() => reject(new Error("timeout")), 5000);
}});

onoNet.close(listener);
console.log("ok pull-read", port);
process.exit(0);
"#
        ),
    )
    .unwrap();

    let output = Command::new("node")
        .arg(&driver)
        .output()
        .expect("spawn node");
    let stdout = String::from_utf8_lossy(&output.stdout);
    let stderr = String::from_utf8_lossy(&output.stderr);
    assert!(
        output.status.success(),
        "pull-read round-trip failed status={:?}\nstdout: {stdout}\nstderr: {stderr}",
        output.status
    );
    assert!(
        stdout.contains("ok pull-read"),
        "expected ok line, stdout: {stdout}"
    );
}
