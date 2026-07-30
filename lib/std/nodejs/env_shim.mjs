import { Some, None } from "../../runtime/ono_runtime.mjs";

export function get(name) {
  const v = process.env[String(name)];
  if (v === undefined || v === null) {
    return None;
  }
  return Some(String(v));
}
