// Host process runner for agent tools (bash).
import { spawn } from "node:child_process";
import { Ok, Err, freeze } from "../../runtime/ono_runtime.mjs";

/** Single-ctor shape ProcessError → tag-free record (codegen record emit). */
function processError(message) {
  return freeze({ message: String(message) });
}

/**
 * @param {string} cmd
 * @param {string} argsJson JSON array of strings
 * @param {string} cwd
 * @param {number} timeoutMs
 */
export function run(cmd, argsJson, cwd, timeoutMs) {
  return new Promise((resolve) => {
    let args = [];
    try {
      args = JSON.parse(argsJson || "[]");
      if (!Array.isArray(args)) args = [];
    } catch {
      resolve(Err(processError("bad args json")));
      return;
    }
    let settled = false;
    const child = spawn(String(cmd), args.map(String), {
      cwd: cwd ? String(cwd) : process.cwd(),
      env: process.env,
      shell: false,
    });
    let stdout = "";
    let stderr = "";
    const timer = setTimeout(() => {
      if (settled) return;
      settled = true;
      try {
        child.kill("SIGKILL");
      } catch {
        /* ignore */
      }
      resolve(Err(processError("timeout")));
    }, Math.max(1000, Number(timeoutMs) || 30000));

    child.stdout.on("data", (d) => {
      stdout += String(d);
      if (stdout.length > 200_000) stdout = stdout.slice(0, 200_000);
    });
    child.stderr.on("data", (d) => {
      stderr += String(d);
      if (stderr.length > 200_000) stderr = stderr.slice(0, 200_000);
    });
    child.on("error", (e) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      resolve(
        Err(processError(e && e.message ? e.message : String(e))),
      );
    });
    child.on("close", (code) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      resolve(
        Ok(
          freeze({
            exitCode: code == null ? 1 : Number(code),
            stdout,
            stderr,
          }),
        ),
      );
    });
  });
}
