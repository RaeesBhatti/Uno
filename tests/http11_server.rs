//! HTTP/1.1 compliance checks for `examples/http_server`.
//!
//! Builds the example, spawns the Node runtime, and runs a client script
//! that exercises the checklist in `.context/ono-http11/PLAN.md`.

use std::ffi::OsString;
use std::net::TcpStream;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::thread;
use std::time::{Duration, Instant};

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
        .join("http11_server")
        .join(format!("{label}-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&p);
    std::fs::create_dir_all(&p).unwrap();
    p
}

fn wait_for_port(port: u16, timeout: Duration) {
    let start = Instant::now();
    loop {
        if TcpStream::connect(("127.0.0.1", port)).is_ok() {
            return;
        }
        if start.elapsed() > timeout {
            panic!("server did not listen on {port} within {timeout:?}");
        }
        thread::sleep(Duration::from_millis(50));
    }
}

struct ServerGuard {
    child: Child,
}

impl Drop for ServerGuard {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

fn spawn_server(out: &Path) -> ServerGuard {
    let run_main = root().join("lib/runtime/run_main.mjs");
    let main_mjs = out.join("main.mjs");
    // cwd = monorepo root so `examples/http_server/public` resolves for static files.
    let child = Command::new("node")
        .current_dir(root())
        .arg(&run_main)
        .arg(&main_mjs)
        .stdout(Stdio::null())
        .stderr(Stdio::piped())
        .spawn()
        .expect("spawn http server");
    wait_for_port(8788, Duration::from_secs(5));
    ServerGuard { child }
}

#[test]
fn http_server_typechecks() {
    let path = root().join("examples/http_server/main.ono");
    let (code, stdout, stderr) = run_cli(&["check", path.to_str().unwrap()]);
    assert_eq!(
        code, 0,
        "http_server check failed\nstdout: {stdout}\nstderr: {stderr}"
    );
}

#[test]
fn http11_compliance_checklist() {
    let src = root().join("examples/http_server/main.ono");
    let out = tmp_out("compliance");
    let (code, stdout, stderr) = run_cli(&[
        "build",
        src.to_str().unwrap(),
        "--out",
        out.to_str().unwrap(),
    ]);
    assert_eq!(
        code, 0,
        "http_server build failed\nstdout: {stdout}\nstderr: {stderr}"
    );
    assert!(
        out.join("std/nodejs/net_shim.mjs").is_file(),
        "missing net_shim in build out"
    );
    assert!(
        out.join("std/nodejs/fs.mjs").is_file() && out.join("std/nodejs/fs_shim.mjs").is_file(),
        "static server must emit std/nodejs/fs + fs_shim"
    );
    // Option C: no app-local io module; buffering is pure Ono via net.read.
    assert!(
        !out.join("io_shim.mjs").is_file(),
        "io_shim must not be present after Option C"
    );
    assert!(
        !out.join("io.mjs").is_file(),
        "io module must not be present after Option C"
    );
    // Platform net must stay TCP-only (no buffer step / clock / HTTP).
    let net_shim = std::fs::read_to_string(out.join("std/nodejs/net_shim.mjs")).unwrap();
    assert!(
        !net_shim.contains("onBufferStep") && !net_shim.contains("httpDate"),
        "net_shim must not expose buffer/clock helpers:\n{net_shim}"
    );
    assert!(
        net_shim.contains("export function read") && net_shim.contains("export function destroy"),
        "net_shim must expose pull-read + destroy:\n{net_shim}"
    );

    let client = out.join("_http11_client.mjs");
    std::fs::write(&client, HTTP11_CLIENT_JS).unwrap();

    let _server = spawn_server(&out);

    let output = Command::new("node")
        .arg(&client)
        .output()
        .expect("spawn client");
    let stdout = String::from_utf8_lossy(&output.stdout);
    let stderr = String::from_utf8_lossy(&output.stderr);
    assert!(
        output.status.success(),
        "HTTP/1.1 client failed status={:?}\nstdout: {stdout}\nstderr: {stderr}",
        output.status
    );
    assert!(
        stdout.contains("ALL_OK"),
        "expected ALL_OK, stdout: {stdout}\nstderr: {stderr}"
    );
}

const HTTP11_CLIENT_JS: &str = r#"
import net from "node:net";

const HOST = "127.0.0.1";
const PORT = 8788;
const CRLF = "\r\n";

function fail(msg) {
  console.error("FAIL:", msg);
  process.exit(1);
}

function assert(cond, msg) {
  if (!cond) fail(msg);
}

function request(payload, { waitClose = false, timeoutMs = 3000, head = false } = {}) {
  return new Promise((resolve, reject) => {
    const sock = net.createConnection({ host: HOST, port: PORT }, () => {
      sock.write(payload);
      if (!waitClose) {
        // half-close write side only when we expect keep-alive drain via timer
      }
    });
    sock.setEncoding("utf8");
    let buf = "";
    const timer = setTimeout(() => {
      sock.destroy();
      reject(new Error(`timeout after ${timeoutMs}ms; got ${JSON.stringify(buf)}`));
    }, timeoutMs);
    sock.on("data", (c) => {
      buf += c;
    });
    sock.on("end", () => {
      clearTimeout(timer);
      resolve({ body: buf, closed: true });
    });
    sock.on("error", (e) => {
      clearTimeout(timer);
      reject(e);
    });
    if (!waitClose) {
      // Resolve once we have at least one complete header block + body by CL,
      // or after a short idle if keep-alive holds the socket open.
      // HEAD: body is always empty even when Content-Length is non-zero.
      let lastLen = 0;
      let idle = 0;
      const poll = setInterval(() => {
        if (buf.length === lastLen && buf.length > 0) {
          idle += 1;
        } else {
          idle = 0;
          lastLen = buf.length;
        }
        if (idle >= 4 && looksComplete(buf, { head })) {
          clearInterval(poll);
          clearTimeout(timer);
          sock.end();
          resolve({ body: buf, closed: false, sock });
        }
      }, 25);
      sock.on("end", () => clearInterval(poll));
      sock.on("close", () => clearInterval(poll));
    }
  });
}

function looksComplete(buf, { head = false } = {}) {
  const sep = buf.indexOf("\r\n\r\n");
  if (sep < 0) return false;
  if (head) {
    // HEAD response ends at header block; CL describes the would-be body only.
    return true;
  }
  const headers = buf.slice(0, sep);
  const cl = headers.match(/content-length:\s*(\d+)/i);
  const n = cl ? Number(cl[1]) : 0;
  return buf.length >= sep + 4 + n;
}

function parseHttp(raw) {
  const sep = raw.indexOf("\r\n\r\n");
  assert(sep >= 0, `no header end in ${JSON.stringify(raw)}`);
  const head = raw.slice(0, sep);
  const body = raw.slice(sep + 4);
  const lines = head.split("\r\n");
  const statusLine = lines[0];
  const m = statusLine.match(/^HTTP\/1\.1 (\d{3}) (.+)$/);
  assert(m, `bad status line: ${statusLine}`);
  const headers = {};
  for (let i = 1; i < lines.length; i++) {
    const idx = lines[i].indexOf(":");
    if (idx < 0) continue;
    const name = lines[i].slice(0, idx).trim().toLowerCase();
    const value = lines[i].slice(idx + 1).trim();
    headers[name] = value;
  }
  return {
    status: Number(m[1]),
    reason: m[2],
    headers,
    body,
  };
}

function splitResponses(raw) {
  const out = [];
  let rest = raw;
  while (rest.length > 0) {
    const sep = rest.indexOf("\r\n\r\n");
    if (sep < 0) break;
    const headers = rest.slice(0, sep);
    const clMatch = headers.match(/content-length:\s*(\d+)/i);
    const n = clMatch ? Number(clMatch[1]) : 0;
    const total = sep + 4 + n;
    if (rest.length < total) break;
    out.push(rest.slice(0, total));
    rest = rest.slice(total);
  }
  return out;
}

// 1. GET / with Host → 200 index.html from nodejs:fs
{
  const r = await request(`GET / HTTP/1.1${CRLF}Host: localhost${CRLF}${CRLF}`);
  const res = parseHttp(r.body);
  assert(res.status === 200, `GET / status ${res.status}`);
  assert(res.headers.date, "Date header missing");
  assert(res.headers["content-length"] !== undefined, "CL missing");
  assert(res.body.includes("Ono static"), `index body: ${JSON.stringify(res.body)}`);
  assert(
    (res.headers["content-type"] || "").includes("text/html"),
    `content-type ${res.headers["content-type"]}`,
  );
  console.log("ok GET Host static index");
}

// 2. GET without Host on 1.1 → 400
{
  const r = await request(`GET / HTTP/1.1${CRLF}${CRLF}`, { waitClose: true });
  const res = parseHttp(r.body);
  assert(res.status === 400, `no Host expected 400 got ${res.status}`);
  console.log("ok GET no Host");
}

// 3. HEAD /hello.txt → 200, empty body, CL matches GET body length
{
  const getR = await request(
    `GET /hello.txt HTTP/1.1${CRLF}Host: localhost${CRLF}${CRLF}`,
  );
  const getRes = parseHttp(getR.body);
  assert(getRes.status === 200, `GET /hello.txt status ${getRes.status}`);
  assert(getRes.body === "hello from disk\n", `GET body ${JSON.stringify(getRes.body)}`);
  const headR = await request(
    `HEAD /hello.txt HTTP/1.1${CRLF}Host: localhost${CRLF}${CRLF}`,
    { head: true },
  );
  const headRes = parseHttp(headR.body);
  assert(headRes.status === 200, `HEAD status ${headRes.status}`);
  assert(headRes.body === "", `HEAD body not empty: ${JSON.stringify(headRes.body)}`);
  assert(
    headRes.headers["content-length"] === getRes.headers["content-length"],
    `HEAD CL ${headRes.headers["content-length"]} != GET ${getRes.headers["content-length"]}`,
  );
  assert(
    headRes.headers["content-length"] === String(getRes.body.length),
    "CL should match GET body length",
  );
  console.log("ok HEAD static file");
}

// 3b. Unsafe path rejected (disallowed segment chars / empty segments → 403)
// Note: URL path normalization may strip raw `..` before routing; we still reject
// non-alphanumeric segment characters here.
{
  const r = await request(
    `GET /hello!.txt HTTP/1.1${CRLF}Host: localhost${CRLF}${CRLF}`,
  );
  const res = parseHttp(r.body);
  assert(res.status === 403, `bad segment expected 403 got ${res.status}`);
  console.log("ok unsafe path forbidden");
}

// 3c. Nested file
{
  const r = await request(
    `GET /nested/note.txt HTTP/1.1${CRLF}Host: localhost${CRLF}${CRLF}`,
  );
  const res = parseHttp(r.body);
  assert(res.status === 200, `nested status ${res.status}`);
  assert(res.body === "nested file ok\n", `nested body ${JSON.stringify(res.body)}`);
  console.log("ok nested static file");
}

// 4. Two GETs on one keep-alive connection
{
  const payload =
    `GET /health HTTP/1.1${CRLF}Host: localhost${CRLF}${CRLF}` +
    `GET /hello.txt HTTP/1.1${CRLF}Host: localhost${CRLF}${CRLF}`;
  const r = await request(payload);
  const parts = splitResponses(r.body);
  assert(parts.length >= 2, `expected 2 responses, got ${parts.length}: ${JSON.stringify(r.body)}`);
  const a = parseHttp(parts[0]);
  const b = parseHttp(parts[1]);
  assert(a.status === 200 && a.body === "ok\n", `first keep-alive ${JSON.stringify(a)}`);
  assert(b.status === 200 && b.body === "hello from disk\n", `second keep-alive ${JSON.stringify(b)}`);
  console.log("ok keep-alive two GETs");
}

// 5. Connection: close → connection ends after response
{
  const r = await request(
    `GET /health HTTP/1.1${CRLF}Host: localhost${CRLF}Connection: close${CRLF}${CRLF}`,
    { waitClose: true },
  );
  assert(r.closed, "expected server to close after Connection: close");
  const res = parseHttp(r.body);
  assert(res.status === 200, `close status ${res.status}`);
  assert(
    (res.headers.connection || "").toLowerCase() === "close",
    `expected Connection: close, got ${res.headers.connection}`,
  );
  console.log("ok Connection close");
}

// 6. POST with Content-Length body → readable
{
  const body = "echo-me-please";
  const r = await request(
    `POST /echo HTTP/1.1${CRLF}Host: localhost${CRLF}Content-Length: ${body.length}${CRLF}${CRLF}${body}`,
  );
  const res = parseHttp(r.body);
  assert(res.status === 200, `POST status ${res.status}`);
  assert(res.body === body, `POST body ${JSON.stringify(res.body)}`);
  console.log("ok POST echo");
}

// 7. Transfer-Encoding: chunked → 501
{
  const r = await request(
    `POST /echo HTTP/1.1${CRLF}Host: localhost${CRLF}Transfer-Encoding: chunked${CRLF}${CRLF}`,
    { waitClose: true },
  );
  const res = parseHttp(r.body);
  assert(res.status === 501, `TE expected 501 got ${res.status}`);
  console.log("ok TE 501");
}

// 8. Path with query routes to /health
{
  const r = await request(
    `GET /health?x=1 HTTP/1.1${CRLF}Host: localhost${CRLF}${CRLF}`,
  );
  const res = parseHttp(r.body);
  assert(res.status === 200 && res.body === "ok\n", `query route ${JSON.stringify(res)}`);
  console.log("ok query path");
}

// 9. Unknown path → 404
{
  const r = await request(
    `GET /nope HTTP/1.1${CRLF}Host: localhost${CRLF}${CRLF}`,
  );
  const res = parseHttp(r.body);
  assert(res.status === 404, `expected 404 got ${res.status}`);
  console.log("ok 404");
}

// 10. Date header present + HTTP/1.1 status line (covered above; re-assert)
{
  const r = await request(
    `GET / HTTP/1.1${CRLF}Host: localhost${CRLF}${CRLF}`,
  );
  assert(r.body.startsWith("HTTP/1.1 "), `status line: ${r.body.slice(0, 20)}`);
  const res = parseHttp(r.body);
  assert(res.headers.date, "Date missing");
  console.log("ok Date + status line");
}

// 11. HTTP/1.0 default close (no Connection header)
{
  const r = await request(
    `GET /health HTTP/1.0${CRLF}Host: localhost${CRLF}${CRLF}`,
    { waitClose: true },
  );
  assert(r.closed, "HTTP/1.0 should close by default");
  const res = parseHttp(r.body);
  assert(res.status === 200, `HTTP/1.0 status ${res.status}`);
  console.log("ok HTTP/1.0 close default");
}

// 12. Oversize headers → connection dropped (no complete response required)
{
  const huge = "X".repeat(9000);
  await new Promise((resolve, reject) => {
    const sock = net.createConnection({ host: HOST, port: PORT }, () => {
      sock.write(`GET / HTTP/1.1${CRLF}Host: localhost${CRLF}X-Big: ${huge}${CRLF}${CRLF}`);
    });
    sock.setEncoding("utf8");
    let buf = "";
    const timer = setTimeout(() => {
      sock.destroy();
      // Either destroy without response or partial — both acceptable for oversize.
      resolve(buf);
    }, 1500);
    sock.on("data", (c) => {
      buf += c;
    });
    sock.on("close", () => {
      clearTimeout(timer);
      resolve(buf);
    });
    sock.on("error", () => {
      clearTimeout(timer);
      resolve(buf);
    });
  }).then((buf) => {
    // Must not successfully serve a 200 for the oversize request.
    if (buf.includes("HTTP/1.1 200")) {
      fail(`oversize headers should not 200, got ${JSON.stringify(buf)}`);
    }
    console.log("ok oversize headers");
  });
}

console.log("ALL_OK");
process.exit(0);
"#;
