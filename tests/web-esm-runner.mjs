// Test-only ECMAScript harness for browser-neutral web artifacts.
// This is not an Ono runtime or supported build target.

import { pathToFileURL } from "node:url";
import { resolve } from "node:path";

const target = process.argv[2];
if (!target) {
  throw new Error("web-esm-runner requires an emitted entry module");
}

const entryUrl = pathToFileURL(resolve(target));
const [mod, runtime] = await Promise.all([
  import(entryUrl.href),
  import(new URL("./runtime/ono_runtime.mjs", entryUrl).href),
]);
if (typeof mod.main !== "function") {
  throw new Error("emitted web test module has no main export");
}

const value = await mod.main();
if (runtime.isErr(value)) {
  console.error("main returned Err:", value.value);
  process.exitCode = 1;
} else {
  const outcome = runtime.isOk(value) ? value.value : value;
  if (typeof outcome === "number") process.exitCode = outcome;
}
