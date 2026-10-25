// Pre-generates every `/_next/image` response the reference app can produce
// for the catalog images, with the encoder Next.js 15.6.0-canary.60 uses at
// request time (`next/dist/server/image-optimizer.js`, `optimizeImage`):
// sharp 0.34.5 (libvips 8.17.3), `.rotate()`, `.resize(width, undefined,
// { withoutEnlargement: true })`, then AVIF `{ quality: q - 20, effort: 3 }`,
// WebP `{ quality: q }` or PNG `{ quality: q }`. Every allowed width (device
// sizes + image sizes) and the single allowed quality (75) are produced, so
// the Uno server serves the same bytes for the same URL without an encoder.
// The ETag is Next's `getImageEtag`: SHA-256 of the bytes, base64url.
//
// usage: node examples/commerce/tools/image-variants.mjs \
//   --fixtures <abs fixture dir> --out <abs output dir> --formats avif,webp,png
//
// Incremental: an existing variant file is reused only when its recorded
// source digest matches; the manifest is rewritten from scratch every run.
import sharp from "sharp";
import { createHash } from "node:crypto";
import { existsSync, mkdirSync, readFileSync, renameSync, writeFileSync } from "node:fs";
import { isAbsolute, join } from "node:path";
import { parseArgs } from "node:util";

const { values } = parseArgs({
  options: {
    fixtures: { type: "string" },
    out: { type: "string" },
    formats: { type: "string" },
  },
  strict: true,
});
for (const name of ["fixtures", "out", "formats"]) {
  if (!values[name]) throw new Error(`--${name} is required`);
}
if (!isAbsolute(values.fixtures) || !isAbsolute(values.out)) {
  throw new Error("--fixtures and --out must be absolute paths");
}
const ENCODERS = {
  avif: { extension: "avif", contentType: "image/avif", apply: (t, q) => t.avif({ quality: Math.max(q - 20, 1), effort: 3 }) },
  webp: { extension: "webp", contentType: "image/webp", apply: (t, q) => t.webp({ quality: q }) },
  png: { extension: "png", contentType: "image/png", apply: (t, q) => t.png({ quality: q }) },
};
const formats = values.formats.split(",");
for (const format of formats) {
  if (!(format in ENCODERS)) throw new Error(`unknown format '${format}' (expected avif, webp, png)`);
}
// Next.js defaults (the reference config sets neither list) and its `qualities: [75]`.
const DEVICE_SIZES = [640, 750, 828, 1080, 1200, 1920, 2048, 3840];
const IMAGE_SIZES = [32, 48, 64, 96, 128, 256, 384];
const WIDTHS = [...DEVICE_SIZES, ...IMAGE_SIZES];
const QUALITY = 75;
// Next's optimizer options: `limitInputPixels` 268402689, default sequential read.
const SHARP_INPUT = { limitInputPixels: 268402689 };

const catalog = JSON.parse(readFileSync(join(values.fixtures, "catalog.json"), "utf8"));
const files = catalog.products.flatMap((product) => product.images.map((image) => image.file));
if (new Set(files).size !== files.length) throw new Error("catalog.json names an image file twice");

const sha256 = (buffer) => createHash("sha256").update(buffer).digest();
mkdirSync(values.out, { recursive: true });
const manifestPath = join(values.out, "manifest.json");
const previous = existsSync(manifestPath) ? JSON.parse(readFileSync(manifestPath, "utf8")) : { images: [] };
const previousBySource = new Map(previous.images.map((image) => [image.file, image]));

const images = [];
let encoded = 0;
let reused = 0;
for (const file of files) {
  const source = readFileSync(join(values.fixtures, "images", file));
  const sourceDigest = sha256(source).toString("hex");
  const metadata = await sharp(source, SHARP_INPUT).metadata();
  if (metadata.format !== "png") throw new Error(`${file} is not a PNG (${metadata.format})`);
  const stem = file.replace(/\.png$/, "");
  const prior = previousBySource.get(file);
  const reusable = prior && prior.sourceSha256 === sourceDigest ? prior : null;
  mkdirSync(join(values.out, stem), { recursive: true });
  const variants = [];
  for (const width of WIDTHS) {
    // withoutEnlargement: wider requests re-encode at the original width.
    const effective = Math.min(width, metadata.width);
    const entry = { width, encodings: {} };
    for (const format of formats) {
      const encoder = ENCODERS[format];
      const relative = `${stem}/${effective}.${encoder.extension}`;
      const target = join(values.out, relative);
      const known = reusable?.variants.find((v) => v.width === width)?.encodings[format];
      let buffer;
      if (known && known.path === relative && existsSync(target)) {
        buffer = readFileSync(target);
        if (sha256(buffer).toString("base64url") !== known.etag) throw new Error(`${target} changed since it was generated`);
        reused += 1;
      } else {
        const existing = variants.flatMap((v) => Object.values(v.encodings)).find((e) => e.path === relative);
        if (existing) {
          buffer = readFileSync(target);
        } else {
          const transformer = sharp(source, SHARP_INPUT).timeout({ seconds: 7 }).rotate();
          transformer.resize(width, undefined, { withoutEnlargement: true });
          encoder.apply(transformer, QUALITY);
          buffer = await transformer.toBuffer();
          writeFileSync(`${target}.partial`, buffer);
          renameSync(`${target}.partial`, target);
          encoded += 1;
        }
      }
      entry.encodings[format] = {
        path: relative,
        contentType: encoder.contentType,
        bytes: buffer.byteLength,
        etag: sha256(buffer).toString("base64url"),
      };
    }
    variants.push(entry);
  }
  images.push({ file, sourceSha256: sourceDigest, sourceBytes: source.byteLength, width: metadata.width, height: metadata.height, variants });
  console.log(`${file}: ${variants.length} widths x ${formats.length} formats`);
}
const manifest = {
  format: "uno-commerce-image-variants-v1",
  generator: { sharp: sharp.versions.sharp, vips: sharp.versions.vips },
  quality: QUALITY,
  widths: WIDTHS,
  formats,
  images,
};
writeFileSync(`${manifestPath}.partial`, `${JSON.stringify(manifest, null, 2)}\n`);
renameSync(`${manifestPath}.partial`, manifestPath);
console.log(`image variants: ${encoded} encoded, ${reused} reused, manifest ${manifestPath}`);
