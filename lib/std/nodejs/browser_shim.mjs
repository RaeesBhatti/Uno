// nodejs:browser host — tab Map + fetch only. Title/JSON live in browser.ono.
import path from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));

async function loadRuntime() {
  const candidates = [path.resolve(__dirname, "../../runtime/ono_runtime.mjs")];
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

/** @type {Map<string, { url: string, title: string, history: string[], html: string, lastSnapshotAt: number, fetchStatus: number }>} */
const tabs = new Map();

function err(message) {
  return Err(freeze({ tag: "BrowserError", message: String(message) }));
}

function blank() {
  return {
    url: "about:blank",
    title: "New tab",
    history: [],
    html: '<!doctype html><html><body data-tilda-browser-snap="1"><p>about:blank</p></body></html>',
    lastSnapshotAt: Date.now(),
    fetchStatus: 0,
  };
}

export function ensure(workspaceId) {
  const id = String(workspaceId || "default");
  if (!tabs.has(id)) tabs.set(id, blank());
  return Ok(id);
}

export async function fetchHtml(url) {
  try {
    const res = await fetch(String(url), {
      redirect: "follow",
      headers: {
        "User-Agent": "tilda-ono-browser-driver/1.0",
        Accept: "text/html,application/xhtml+xml",
      },
    });
    const body = await res.text();
    return Ok(
      freeze({
        status: Number(res.status),
        body,
        finalUrl: String(res.url || url),
      }),
    );
  } catch (e) {
    return err(e && e.message ? e.message : e);
  }
}

export function storeTab(workspaceId, url, title, html, fetchStatus) {
  const id = String(workspaceId || "default");
  const prev = tabs.get(id) || blank();
  const history = prev.history.slice();
  history.push(prev.url);
  tabs.set(id, {
    url: String(url),
    title: String(title),
    history,
    html: String(html ?? ""),
    lastSnapshotAt: Date.now(),
    fetchStatus: Number(fetchStatus) || 0,
  });
  return Ok(null);
}

export function loadTab(workspaceId) {
  const id = String(workspaceId || "default");
  const t = tabs.get(id) || blank();
  return Ok(
    freeze({
      url: t.url,
      title: t.title,
      historyLen: t.history.length,
      html: t.html,
      fetchStatus: t.fetchStatus,
      lastSnapshotAt: t.lastSnapshotAt,
    }),
  );
}

export function blankAbout(workspaceId) {
  const id = String(workspaceId || "default");
  const prev = tabs.get(id) || blank();
  const history = prev.history.slice();
  history.push(prev.url);
  const b = blank();
  b.history = history;
  tabs.set(id, b);
  return Ok(null);
}
