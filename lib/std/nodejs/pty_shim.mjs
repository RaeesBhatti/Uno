// Host local shell sessions for terminal UI (not sandbox NIFs).
// Minimal: spawn bash -i, buffer output, accept input.
import { spawn } from "node:child_process";
import crypto from "node:crypto";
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

/** @type {Map<string, { child: import('child_process').ChildProcess, workspaceId: string, buf: string, alive: boolean }>} */
const sessions = new Map();

function err(message) {
  return Err(freeze({ tag: "PtyError", message: String(message) }));
}

/**
 * @param {string} workspaceId
 * @param {number} cols
 * @param {number} rows
 */
export function start(workspaceId, cols, rows) {
  try {
    const sessionId = "pty_" + crypto.randomBytes(12).toString("hex");
    const cwd = process.cwd();
    const child = spawn("/bin/bash", ["-i"], {
      cwd,
      env: {
        ...process.env,
        TERM: "xterm-256color",
        COLUMNS: String(cols || 80),
        LINES: String(rows || 24),
        TILDA_WORKSPACE: String(workspaceId || ""),
      },
      stdio: ["pipe", "pipe", "pipe"],
    });
    const state = {
      child,
      workspaceId: String(workspaceId || ""),
      buf: `$ session ${sessionId} ready (local bash)\r\n`,
      alive: true,
    };
    const append = (chunk) => {
      state.buf += String(chunk);
      if (state.buf.length > 200_000) {
        state.buf = state.buf.slice(-150_000);
      }
    };
    child.stdout.on("data", append);
    child.stderr.on("data", append);
    child.on("close", (code) => {
      state.alive = false;
      append(`\r\n[session exited ${code}]\r\n`);
    });
    child.on("error", (e) => {
      state.alive = false;
      append(`\r\n[session error: ${e && e.message ? e.message : e}]\r\n`);
    });
    sessions.set(sessionId, state);
    return Ok(freeze({ sessionId, workspaceId: String(workspaceId || "") }));
  } catch (e) {
    return err(e && e.message ? e.message : e);
  }
}

/**
 * @param {string} sessionId
 * @param {string} data
 */
export function write(sessionId, data) {
  const s = sessions.get(String(sessionId));
  if (!s || !s.alive || !s.child.stdin) {
    return err("session not writable");
  }
  try {
    s.child.stdin.write(String(data));
    return Ok(null);
  } catch (e) {
    return err(e && e.message ? e.message : e);
  }
}

/**
 * @param {string} sessionId
 */
export function read(sessionId) {
  const s = sessions.get(String(sessionId));
  if (!s) return err("session not found");
  const out = s.buf;
  s.buf = "";
  return Ok(out);
}

/**
 * @param {string} workspaceId
 */
export function list(workspaceId) {
  const wid = String(workspaceId || "");
  const items = [];
  for (const [id, s] of sessions) {
    if (!wid || s.workspaceId === wid) {
      items.push({
        session_id: id,
        workspace_id: s.workspaceId,
        alive: s.alive,
      });
    }
  }
  return JSON.stringify({ sessions: items });
}

/**
 * @param {string} sessionId
 */
export function kill(sessionId) {
  const s = sessions.get(String(sessionId));
  if (!s) return err("session not found");
  try {
    s.child.kill("SIGTERM");
    sessions.delete(String(sessionId));
    return Ok(null);
  } catch (e) {
    return err(e && e.message ? e.message : e);
  }
}
