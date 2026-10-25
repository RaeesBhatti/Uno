// Test-only ECMAScript harness for browser-neutral web artifacts.
// This is not a Uno runtime or supported build target.

import { pathToFileURL } from "node:url";
import { resolve } from "node:path";

let entryUrl;
let runtimeUrl;
if (process.argv[2] === "--assemble") {
  if (process.argv.length !== 7) {
    throw new Error("usage: web-esm-runner --assemble <manifest> <deployment-directory> <entry-output> <target>");
  }
  const { assembleWeb } = await import("../packages/dev/web.mjs");
  const assembled = await assembleWeb({
    manifestPath: resolve(process.argv[3]),
    outputDir: resolve(process.argv[4]),
    entryOutput: process.argv[5],
    target: [process.argv[6]],
  });
  entryUrl = pathToFileURL(assembled.entry);
  // These harness classifiers inspect globally tagged results only. The
  // application bundle keeps its own single, manifest-selected runtime.
  runtimeUrl = "#uno-runtime";
} else {
  if (process.argv.length !== 3) {
    throw new Error("usage: web-esm-runner <emitted-entry-module>");
  }
  entryUrl = pathToFileURL(resolve(process.argv[2]));
  runtimeUrl = new URL("./runtime/uno_runtime.mjs", entryUrl).href;
}
const [mod, runtime] = await Promise.all([import(entryUrl.href), import(runtimeUrl)]);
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
