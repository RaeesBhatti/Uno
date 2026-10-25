// Per-screenshot pixel comparison of the Uno port against the reference
// record. For every reference PNG it reports whether the candidate exists,
// whether the dimensions match, and the share of differing pixels
// (pixelmatch, threshold 0 = exact colour match, anti-aliasing counted).
// Writes a Markdown table and a diff image per differing screenshot.
//
//   node visual-diff.mjs --reference <abs screenshots dir> --candidate <abs screenshots dir> --out <abs dir>
//
// Both screenshot directories contain `<device>-<scheme>/<name>.png`.
import pixelmatch from "pixelmatch";
import { PNG } from "pngjs";
import { existsSync, mkdirSync, readdirSync, readFileSync, writeFileSync } from "node:fs";
import { isAbsolute, join } from "node:path";
import { parseArgs } from "node:util";

const { values } = parseArgs({
  options: { reference: { type: "string" }, candidate: { type: "string" }, out: { type: "string" } },
  strict: true,
});
for (const name of ["reference", "candidate", "out"]) {
  if (!values[name] || !isAbsolute(values[name])) throw new Error(`--${name} <absolute path> is required`);
}
mkdirSync(values.out, { recursive: true });

const rows = [];
for (const run of readdirSync(values.reference).sort()) {
  const referenceRun = join(values.reference, run);
  for (const file of readdirSync(referenceRun).filter((name) => name.endsWith(".png")).sort()) {
    const name = file.replace(/\.png$/, "");
    const candidatePath = join(values.candidate, run, file);
    if (!existsSync(candidatePath)) {
      rows.push({ run, name, status: "missing", detail: "no candidate screenshot" });
      continue;
    }
    const reference = PNG.sync.read(readFileSync(join(referenceRun, file)));
    const candidate = PNG.sync.read(readFileSync(candidatePath));
    if (reference.width !== candidate.width || reference.height !== candidate.height) {
      // Compare the common area so the report still says how close it is.
      const width = Math.min(reference.width, candidate.width);
      const height = Math.min(reference.height, candidate.height);
      const differing = compare(reference, candidate, width, height, null);
      rows.push({
        run, name, status: "size",
        detail: `${reference.width}x${reference.height} vs ${candidate.width}x${candidate.height}; common area ${percent(differing, width * height)} differ`,
        share: differing / (width * height),
      });
      continue;
    }
    const diff = new PNG({ width: reference.width, height: reference.height });
    const differing = compare(reference, candidate, reference.width, reference.height, diff);
    const share = differing / (reference.width * reference.height);
    if (differing > 0) {
      mkdirSync(join(values.out, run), { recursive: true });
      writeFileSync(join(values.out, run, `${name}.diff.png`), PNG.sync.write(diff));
    }
    rows.push({ run, name, status: differing === 0 ? "identical" : "differs", detail: `${differing} px (${percent(differing, reference.width * reference.height)})`, share });
  }
}

function crop(image, width, height) {
  if (image.width === width && image.height === height) return image.data;
  const out = Buffer.alloc(width * height * 4);
  for (let y = 0; y < height; y += 1) {
    image.data.copy(out, y * width * 4, y * image.width * 4, y * image.width * 4 + width * 4);
  }
  return out;
}

function compare(reference, candidate, width, height, diff) {
  return pixelmatch(crop(reference, width, height), crop(candidate, width, height), diff ? diff.data : null, width, height, {
    threshold: 0,
    includeAA: true,
  });
}

function percent(count, total) {
  return `${((100 * count) / total).toFixed(3)}%`;
}

const counts = rows.reduce((acc, row) => ((acc[row.status] = (acc[row.status] ?? 0) + 1), acc), {});
const lines = [
  "# Visual parity: Uno port vs reference screenshots",
  "",
  `Screenshots: ${rows.length}; ${Object.entries(counts).map(([k, v]) => `${k} ${v}`).join(", ")}.`,
  "",
  "| Run | Screenshot | Result | Detail |",
  "| --- | --- | --- | --- |",
  ...rows.map((row) => `| ${row.run} | ${row.name} | ${row.status} | ${row.detail} |`),
  "",
];
writeFileSync(join(values.out, "report.md"), lines.join("\n"));
writeFileSync(join(values.out, "report.json"), JSON.stringify(rows, null, 2));
console.log(lines.slice(0, 3).join("\n"));
