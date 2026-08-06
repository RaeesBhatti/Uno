import { writeFile } from "node:fs/promises";

import { initial, renderSsr } from "./dist/main.mjs";

const destination = new URL("./index.html", import.meta.url);
const document = renderSsr(initial);

if (!document.startsWith("<!DOCTYPE html>\n<html ")) {
  throw new Error("todo SSR renderer did not produce a complete HTML document");
}

await writeFile(destination, document, { encoding: "utf8" });
process.stdout.write(`wrote ${destination.pathname} (${document.length} bytes)\n`);
