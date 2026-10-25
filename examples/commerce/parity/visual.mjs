// Visual parity in one command: capture every route and UI state of an app
// (capture.mjs: screens and the cart flow, desktop and mobile, light and
// dark), then diff them against a reference screenshot directory.
// Screen captures are resumable (existing PNGs are kept); delete --out for
// a fresh run. Each capture step fails fast on its first error.
//
//   node parity/visual.mjs --app <uno|reference> --base <url> --out <abs dir> \
//     --reference-screenshots <abs dir> --chromium /usr/lib/chromium/chromium
//
// Output: <out>/screenshots/<device>-<scheme>/*.png, <out>/diff/report.md.
import { spawnSync } from "node:child_process";
import { dirname, isAbsolute, join } from "node:path";
import { fileURLToPath } from "node:url";
import { parseArgs } from "node:util";

const { values } = parseArgs({
  options: {
    app: { type: "string" },
    base: { type: "string" },
    out: { type: "string" },
    "reference-screenshots": { type: "string" },
    chromium: { type: "string" },
  },
  strict: true,
});
for (const name of ["app", "base", "out", "reference-screenshots", "chromium"]) {
  if (!values[name]) throw new Error(`--${name} is required`);
}
if (!isAbsolute(values.out) || !isAbsolute(values["reference-screenshots"])) throw new Error("--out and --reference-screenshots must be absolute");
const here = dirname(fileURLToPath(import.meta.url));

function step(script, args) {
  console.log(`> ${script} ${args.join(" ")}`);
  const result = spawnSync(process.execPath, [join(here, script), ...args], { stdio: "inherit" });
  if (result.status !== 0) throw new Error(`${script} failed (exit ${result.status}); rerun to resume`);
}

for (const device of ["desktop", "mobile"]) {
  for (const scheme of ["light", "dark"]) {
    for (const part of ["screens", "cart"]) {
      step("capture.mjs", ["--app", values.app, "--base", values.base, "--out", values.out, "--chromium", values.chromium, "--part", part, "--device", device, "--scheme", scheme]);
    }
  }
}
step("visual-diff.mjs", ["--reference", values["reference-screenshots"], "--candidate", join(values.out, "screenshots"), "--out", join(values.out, "diff")]);
