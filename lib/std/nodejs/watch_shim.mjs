// File watch host for dev HMR (chokidar).
import path from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";
import { createRequire } from "node:module";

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

function loadChokidar() {
  const require = createRequire(import.meta.url);
  try {
    return require("chokidar");
  } catch {
    const r2 = createRequire(path.resolve(process.cwd(), "package.json"));
    return r2("chokidar");
  }
}

const chokidar = loadChokidar();

/** @type {Map<string, import("chokidar").FSWatcher>} */
const watchers = new Map();
let nextId = 1;

/**
 * @param {string} dir
 * @param {(path: string) => void} onChange
 */
export function watchDir(dir, onChange) {
  try {
    const id = String(nextId++);
    const w = chokidar.watch(String(dir), {
      ignoreInitial: true,
      awaitWriteFinish: { stabilityThreshold: 80, pollInterval: 20 },
    });
    const fire = (p) => {
      try {
        onChange(String(p));
      } catch (e) {
        console.error("[watch] onChange error", e);
      }
    };
    w.on("change", fire);
    w.on("add", fire);
    w.on("unlink", fire);
    watchers.set(id, w);
    return Ok(freeze({ id }));
  } catch (e) {
    return Err(freeze({ tag: "WatchError", message: String(e && e.message ? e.message : e) }));
  }
}

export function closeWatch(handle) {
  try {
    const id = handle && handle.id;
    const w = watchers.get(id);
    if (w) {
      w.close();
      watchers.delete(id);
    }
    return Ok(null);
  } catch (e) {
    return Err(freeze({ tag: "WatchError", message: String(e && e.message ? e.message : e) }));
  }
}
