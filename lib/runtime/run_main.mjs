// Thin entry helper: node path/to/run_main.mjs path/to/module.mjs
// Awaits exported main() when present; prints Err via console and exits 1.

import { pathToFileURL } from "node:url";
import { resolve } from "node:path";

const target = process.argv[2];
if (!target) {
  console.error("usage: node run_main.mjs <module.mjs>");
  process.exit(2);
}

const url = pathToFileURL(resolve(target)).href;
const mod = await import(url);
if (typeof mod.main !== "function") {
  console.error("error: module has no exported main()");
  process.exit(2);
}

const result = await mod.main();
// main may return AsyncResult (Promise of Result), Result, or any non-Result success payload.
const resolved = result && typeof result.then === "function" ? await result : result;
if (
  resolved &&
  typeof resolved === "object" &&
  Object.prototype.hasOwnProperty.call(resolved, "tag") &&
  resolved.tag === "Err"
) {
  console.error("main returned Err:", resolved.value);
  process.exit(1);
}
// Do not force process.exit(0). Long-lived programs (e.g. nodejs/net servers)
// keep the event loop alive via open handles; one-shot mains exit naturally
// when nothing remains scheduled.
