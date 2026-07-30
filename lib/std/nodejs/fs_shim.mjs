// nodejs/fs shim — read-only fs for static file serving.
import fs from "node:fs";
import {
  Ok,
  Err,
  freeze,
  nullaryCtor,
  shapeCtor,
} from "../../runtime/ono_runtime.mjs";

function notFound(message) {
  return shapeCtor("NotFound", { message: String(message) });
}

function permission(message) {
  return shapeCtor("Permission", { message: String(message) });
}

function ioError(message) {
  return shapeCtor("IoError", { message: String(message) });
}

function mapErr(e) {
  const code = e && e.code;
  const msg = e && e.message ? String(e.message) : String(e);
  if (code === "ENOENT") return notFound(msg);
  if (code === "EACCES" || code === "EPERM") return permission(msg);
  return ioError(msg);
}

const Missing = nullaryCtor("Missing");
const Directory = nullaryCtor("Directory");

/**
 * entry(path) → Result<Entry, IoError>
 * Missing is Ok(Missing), not Err.
 */
export function entry(path) {
  try {
    let st;
    try {
      st = fs.statSync(path);
    } catch (e) {
      if (e && e.code === "ENOENT") {
        return Ok(Missing);
      }
      return Err(mapErr(e));
    }
    if (st.isFile()) {
      return Ok(shapeCtor("File", { size: st.size | 0 }));
    }
    if (st.isDirectory()) {
      return Ok(Directory);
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
