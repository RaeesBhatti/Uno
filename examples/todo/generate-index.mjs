import { writeFile } from "node:fs/promises";

import { initial, renderSsr } from "./dist/main.mjs";
import { isOk } from "../../lib/runtime/uno_runtime.mjs";

const destination = new URL("./index.html", import.meta.url);
const rendered = renderSsr(initial);
if (!isOk(rendered)) {
  throw new Error(`todo SSR failed at ${rendered.value.path}: ${rendered.value.message}`);
}
const document = rendered.value;

if (!document.startsWith("<!DOCTYPE html>\n<html ")) {
  throw new Error("todo SSR renderer did not produce a complete HTML document");
}

await writeFile(destination, document, { encoding: "utf8" });
process.stdout.write(`wrote ${destination.pathname} (${document.length} bytes)\n`);
