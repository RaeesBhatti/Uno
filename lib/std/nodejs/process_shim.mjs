// Host process runner for agent tools (bash).
import { spawn } from "node:child_process";
import path from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));

async function loadRuntime() {
  const candidates = [
    path.resolve(__dirname, "../../runtime/ono_runtime.mjs"),
  ];
  for (const c of candidates) {
    try {
      return await import(pathToFileURL(c).href);
    } catch {
      /* next */
    }
  }
  return {
    Ok: (v) => Object.freeze({ tag: "Ok", value: v }),
    Err: (v) => Object.freeze({ tag: "Err", value: v }),
    freeze: Object.freeze,
  };
}

const { Ok, Err, freeze } = await loadRuntime();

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
      resolve(Err(freeze({ tag: "ProcessError", message: "bad args json" })));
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
      resolve(Err(freeze({ tag: "ProcessError", message: "timeout" })));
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
        Err(
          freeze({
            tag: "ProcessError",
            message: e && e.message ? e.message : String(e),
          }),
        ),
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
