#!/usr/bin/env node
import path from "node:path";
import { assembleWeb } from "./web.mjs";

const [manifestPath, outputDir, entryOutput, ...target] = process.argv.slice(2);
if (!manifestPath || !outputDir || !entryOutput || target.length === 0) {
  console.error("usage: uno-web-assets <manifest> <output-directory> <entry-output> <esbuild-target>...");
  process.exitCode = 2;
} else {
  try {
    const result = await assembleWeb({
      manifestPath: path.resolve(manifestPath),
      outputDir: path.resolve(outputDir),
      entryOutput,
      target,
    });
    console.log(`${result.entry}: assembled`);
  } catch {
    process.exitCode = 2;
  }
}
