// Builds the Uno commerce port: the native server, the assembled browser
// program and the deployable asset directory. Every input is explicit.
//
//   node examples/commerce/build.mjs --compiler <uno> --target-triple <triple> --out <abs dir>
//
// Output layout (<out>):
//   native/server        the native HTTP server (UNO_COMMERCE_ASSET_DIR=<out>/public)
//   compiler-web/        intermediate web modules + uno-web.json (not deployed)
//   public/              the asset directory the server requires:
//     assets.json          manifest (client script names, Open Graph site name)
//     client-<sha>.mjs     the assembled browser program, and its .gz
//     upstream-tailwind.css, sonner.css, favicon.ico, opengraph-image.png,
//     Geist_Variable-s.p.70416cc0.woff2, licenses/
//     image-variants/      every /_next/image response (tools/image-variants.mjs)
import { spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import { chmodSync, cpSync, existsSync, mkdirSync, readFileSync, readdirSync, rmSync, writeFileSync } from "node:fs";
import { dirname, isAbsolute, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { parseArgs } from "node:util";
import { gzipSync, constants } from "node:zlib";

const { values } = parseArgs({
  options: {
    compiler: { type: "string" },
    "target-triple": { type: "string" },
    out: { type: "string" },
  },
  strict: true,
});
for (const name of ["compiler", "target-triple", "out"]) {
  if (!values[name]) throw new Error(`--${name} is required`);
}
if (!isAbsolute(values.out)) throw new Error("--out must be an absolute path");

const app = dirname(fileURLToPath(import.meta.url));
const root = resolve(app, "../..");
const out = values.out;
const compiler = resolve(values.compiler);
const publicDir = join(out, "public");
// The Open Graph card in assets/ was rendered by upstream for this site name.
const OPEN_GRAPH_SITE_NAME = "Acme Store";

function run(command, args, options = {}) {
  const result = spawnSync(command, args, {
    cwd: root,
    env: { ...process.env, UNO_TARGET_TRIPLE: values["target-triple"], ...options.env },
    encoding: "utf8",
    maxBuffer: 64 * 1024 * 1024,
  });
  if (result.error) throw result.error;
  process.stdout.write(result.stdout);
  process.stderr.write(result.stderr);
  if (result.status !== 0) {
    throw new Error(`${command} ${args.join(" ")} failed with exit status ${result.status}`);
  }
}

// The compiler copies its read-only runtime tree into the web output; make a
// previous output writable before replacing it.
function removeTree(path) {
  if (!existsSync(path)) return;
  const walk = (dir) => {
    chmodSync(dir, 0o755);
    for (const entry of readdirSync(dir, { withFileTypes: true })) {
      if (entry.isDirectory()) walk(join(dir, entry.name));
    }
  };
  walk(path);
  rmSync(path, { recursive: true, force: true });
}

const { assembleWeb } = await import("../../packages/dev/web.mjs").catch((cause) => {
  throw new Error("The commerce build needs the web assembler: run `npm ci --prefix packages/dev` first.", { cause });
});

// 1. Native server.
mkdirSync(join(out, "native"), { recursive: true });
run(compiler, ["build", join(app, "server.uno"), "--target", "posix", "--out", join(out, "native")]);

// 2. Browser program: compiler ESM graph, then one closed ES2022 module.
const webIntermediate = join(out, "compiler-web");
removeTree(webIntermediate);
run(compiler, ["build", join(app, "client.uno"), "--target", "web", "--out", webIntermediate]);
const assembled = join(out, "assembled");
removeTree(assembled);
await assembleWeb({
  manifestPath: join(webIntermediate, "uno-web.json"),
  outputDir: assembled,
  entryOutput: "client.mjs",
  target: ["es2022"],
});
const client = readFileSync(join(assembled, "client.mjs"));
const clientName = `client-${createHash("sha256").update(client).digest("hex").slice(0, 16)}.mjs`;

// 3. The asset directory.
mkdirSync(publicDir, { recursive: true });
for (const file of ["upstream-tailwind.css", "sonner.css", "favicon.ico", "opengraph-image.png", "Geist_Variable-s.p.70416cc0.woff2"]) {
  cpSync(join(app, "assets", file), join(publicDir, file));
}
cpSync(join(app, "assets", "licenses"), join(publicDir, "licenses"), { recursive: true });
cpSync(join(app, "LICENSE"), join(publicDir, "licenses", "nextjs-commerce-LICENSE"));
writeFileSync(join(publicDir, clientName), client);
// Static compression is done here, once; the server picks the .gz for
// clients that accept gzip (it has no compressor of its own, see README).
writeFileSync(join(publicDir, `${clientName}.gz`), gzipSync(client, { level: constants.Z_BEST_COMPRESSION }));

// 4. Image variants (incremental: unchanged sources are not re-encoded).
const tools = join(app, "tools");
if (!existsSync(join(tools, "node_modules", "sharp"))) {
  throw new Error("The image variant tool needs its pinned sharp: run `npm ci --prefix examples/commerce/tools` first.");
}
run(process.execPath, [join(tools, "image-variants.mjs"), "--fixtures", join(app, "fixtures"), "--out", join(publicDir, "image-variants"), "--formats", "avif,webp,png"]);

// 5. The manifest the server validates at startup.
writeFileSync(join(publicDir, "assets.json"), `${JSON.stringify({
  format: "uno-commerce-assets-v1",
  openGraphSiteName: OPEN_GRAPH_SITE_NAME,
  clientScript: clientName,
  clientScriptGzip: `${clientName}.gz`,
}, null, 2)}\n`);
removeTree(assembled);
console.log(`Built ${join(out, "native", "server")} and ${publicDir} (client ${clientName})`);
