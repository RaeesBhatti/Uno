import { readFileSync, writeFileSync } from "node:fs";
import { freeze, Ok, Err } from "../ono_runtime.mjs";

export function IoError(message) {
  return freeze({ tag: "IoError", message });
}

export function read(path) {
  try {
    const text = readFileSync(path, "utf8");
    return Ok(text);
  } catch (e) {
    return Err(IoError(String(e && e.message ? e.message : e)));
  }
}

export function write(path, contents) {
  try {
    writeFileSync(path, contents, "utf8");
    return Ok(true); // Written brand
  } catch (e) {
    return Err(IoError(String(e && e.message ? e.message : e)));
  }
}
