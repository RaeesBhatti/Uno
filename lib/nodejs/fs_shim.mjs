// nodejs/fs shim — read-only fs for static file serving.
import fs from "node:fs";
import { freeze } from "../runtime/ono_runtime.mjs";

function notFound(message) {
  return freeze({ tag: "NotFound", message: String(message) });
}

function permission(message) {
  return freeze({ tag: "Permission", message: String(message) });
}

function ioError(message) {
  return freeze({ tag: "IoError", message: String(message) });
}

function mapErr(e) {
  const code = e && e.code;
  const msg = e && e.message ? String(e.message) : String(e);
  if (code === "ENOENT") return notFound(msg);
  if (code === "EACCES" || code === "EPERM") return permission(msg);
  return ioError(msg);
}

function Ok(value) {
  return freeze({ tag: "Ok", value });
}

function Err(error) {
  return freeze({ tag: "Err", error });
}

/**
 * entry(path) → Result<Entry, IoError>
 * Missing is Ok({ tag: "Missing" }), not Err.
 */
export function entry(path) {
  try {
    let st;
    try {
      st = fs.statSync(path);
    } catch (e) {
      if (e && e.code === "ENOENT") {
        return Ok(freeze({ tag: "Missing" }));
      }
      return Err(mapErr(e));
    }
    if (st.isFile()) {
      return Ok(freeze({ tag: "File", size: st.size | 0 }));
    }
    if (st.isDirectory()) {
      return Ok(freeze({ tag: "Directory" }));
    }
    return Err(ioError("not a regular file or directory"));
  } catch (e) {
    return Err(mapErr(e));
  }
}

/**
 * readText(path) → Result<String, IoError>
 */
export function readText(path) {
  try {
    const st = fs.statSync(path);
    if (!st.isFile()) {
      return Err(notFound("not a regular file"));
    }
    const text = fs.readFileSync(path, { encoding: "utf8" });
    return Ok(text);
  } catch (e) {
    return Err(mapErr(e));
  }
}
