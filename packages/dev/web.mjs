import { mkdir, realpath, readFile, stat, writeFile } from "node:fs/promises";
import { constants as fileFlags } from "node:fs";
import path from "node:path";
import * as esbuild from "esbuild";

function fields({ value, names, subject }) {
  if (value === null || typeof value !== "object" || Array.isArray(value)
      || Object.keys(value).length !== names.length
      || names.some((name) => !Object.hasOwn(value, name))) {
    throw new Error(`${subject}: expected fields ${names.join(", ")}`);
  }
}

function absolute({ value, subject }) {
  if (typeof value !== "string" || !path.isAbsolute(value)
      || path.normalize(value) !== value || value.includes("\0")) {
    throw new Error(`${subject}: expected a normalized absolute path`);
  }
  return value;
}

function relative({ value, subject }) {
  if (typeof value !== "string" || value.length === 0 || value.includes("\\")
      || value.includes("\0") || value.includes(":") || value.startsWith("/")
      || value.split("/").some((part) => part === "" || part === "." || part === "..")) {
    throw new Error(`${subject}: expected a contained relative artifact path`);
  }
  return value;
}

async function file({ value, subject }) {
  const canonical = await realpath(value);
  if (!(await stat(canonical)).isFile()) throw new Error(`${subject}: expected a file: ${value}`);
  return canonical;
}

function contains({ root, candidate }) {
  const relativePath = path.relative(root, candidate);
  return relativePath === "" || (!relativePath.startsWith(`..${path.sep}`)
    && relativePath !== ".." && !path.isAbsolute(relativePath));
}

/** Assemble compiler ESM into one closed browser ESM artifact. All configuration is required. */
export async function assembleWeb({ manifestPath, outputDir, entryOutput, target }) {
  try {
    absolute({ value: manifestPath, subject: "manifestPath" });
    absolute({ value: outputDir, subject: "outputDir" });
    relative({ value: entryOutput, subject: "entryOutput" });
    if (!Number.isInteger(fileFlags.O_NOFOLLOW)) {
      throw new Error("web assembly requires a POSIX host with O_NOFOLLOW support");
    }
    if (!Array.isArray(target) || target.length === 0
        || target.some((value) => typeof value !== "string" || value.length === 0)) {
      throw new Error("target: expected an explicit nonempty esbuild target list");
    }
    const manifest = JSON.parse(await readFile(manifestPath, "utf8"));
    fields({ value: manifest, names: ["format", "entry", "sourceRoot", "libraryRoot", "runtimeOutput", "modules", "externs"], subject: manifestPath });
    if (manifest.format !== "uno-web-v1") throw new Error(`unsupported web manifest format: ${manifest.format}`);
    const artifactsRoot = await realpath(path.dirname(manifestPath));
    if (contains({ root: artifactsRoot, candidate: outputDir })
        || contains({ root: outputDir, candidate: artifactsRoot })) {
      throw new Error("outputDir must be separate from the compiler artifact directory");
    }
    await realpath(absolute({ value: manifest.sourceRoot, subject: "sourceRoot" }));
    const libraryOrigin = absolute({ value: manifest.libraryRoot, subject: "libraryRoot" });
    const libraryRoot = await realpath(libraryOrigin);
    const runtimeOutput = relative({ value: manifest.runtimeOutput, subject: "runtimeOutput" });
    const runtimeOrigin = path.join(libraryOrigin, "runtime");
    const runtimeSource = await realpath(path.join(libraryRoot, "runtime"));
    const runtimeEmitted = await realpath(path.join(artifactsRoot, runtimeOutput));
    if (!contains({ root: artifactsRoot, candidate: runtimeEmitted })) {
      throw new Error("runtimeOutput escapes the compiler artifact directory through a symlink");
    }
    // Package metadata is the one explicit runtime import API. Node source
    // tests use its repository targets; deployments select the manifest's
    // emitted runtime owner regardless of the library's physical location.
    const metadata = JSON.parse(await readFile(new URL("../../package.json", import.meta.url), "utf8"));
    fields({ value: metadata, names: ["private", "license", "imports"], subject: "runtime package metadata" });
    if (metadata.private !== true || metadata.imports === null
        || typeof metadata.imports !== "object" || Array.isArray(metadata.imports)) {
      throw new Error("runtime package metadata: expected private package and explicit import map");
    }
    const runtimeImports = new Map();
    for (const [specifier, source] of Object.entries(metadata.imports)) {
      if ((specifier !== "#uno-runtime" && !specifier.startsWith("#uno-runtime/"))
          || typeof source !== "string" || !source.startsWith("./lib/runtime/")) {
        throw new Error(`runtime import map: invalid mapping for ${specifier}`);
      }
      const target = relative({ value: source.slice("./lib/runtime/".length), subject: `runtime import ${specifier}` });
      runtimeImports.set(specifier, path.join(runtimeEmitted, target));
    }
    const capturedByOutput = new Map();
    const capturedBySource = new Map();
    const outputs = new Set();
    const emittedIdentities = new Set();
    const sources = new Set();
    for (const kind of ["modules", "externs"]) {
      if (!Array.isArray(manifest[kind])) throw new Error(`${kind}: expected a list`);
      for (const [index, row] of manifest[kind].entries()) {
        const subject = `${kind}[${index}]`;
        fields({ value: row, names: ["source", "output"], subject });
        const origin = absolute({ value: row.source, subject: `${subject}.source` });
        // The compiler has already captured this file. Canonicalize its directory
        // for dependency identity without requiring or rereading the source leaf.
        const source = path.join(await realpath(path.dirname(origin)), path.basename(origin));
        const output = relative({ value: row.output, subject: `${subject}.output` });
        if (output === runtimeOutput || output.startsWith(`${runtimeOutput}/`)
            || outputs.has(output) || [...outputs].some((other) => other.startsWith(`${output}/`) || output.startsWith(`${other}/`))) {
          throw new Error(`${subject}: colliding artifact output: ${output}`);
        }
        outputs.add(output);
        const emitted = await file({ value: path.join(artifactsRoot, output), subject });
        if (!contains({ root: artifactsRoot, candidate: emitted })) {
          throw new Error(`${subject}: output escapes the compiler artifact directory through a symlink`);
        }
        if (emittedIdentities.has(emitted)) throw new Error(`${subject}: colliding emitted file identity: ${emitted}`);
        emittedIdentities.add(emitted);
        if (kind === "modules") {
          if (sources.has(source)) throw new Error(`${subject}: duplicate source module: ${source}`);
          sources.add(source);
        } else {
          const contents = await readFile(emitted);
          const existing = capturedBySource.get(source);
          if (existing !== undefined && !existing.contents.equals(contents)) {
            throw new Error(`${subject}: conflicting captured extern contents for source: ${source}`);
          }
          const captured = existing ?? { emitted, source, contents };
          capturedByOutput.set(emitted, captured);
          capturedBySource.set(source, captured);
          capturedBySource.set(origin, captured);
        }
      }
    }
    const entry = relative({ value: manifest.entry, subject: "entry" });
    if (!manifest.modules.some((row) => row.output === entry)) {
      throw new Error("entry must identify an emitted source module");
    }
    const skip = {};
    function capturedDestination({ candidate }) {
      const captured = capturedByOutput.get(candidate) ?? capturedBySource.get(candidate);
      if (captured !== undefined) return captured.emitted;
      for (const root of [runtimeOrigin, runtimeSource]) {
        if (contains({ root, candidate })) {
          return path.join(runtimeEmitted, path.relative(root, candidate));
        }
      }
      return candidate;
    }
    const result = await esbuild.build({
      absWorkingDir: artifactsRoot,
      entryPoints: [path.join(artifactsRoot, entry)],
      outfile: path.join(outputDir, entryOutput),
      bundle: true,
      splitting: false,
      format: "esm",
      platform: "browser",
      target,
      packages: "bundle",
      external: [],
      mainFields: ["browser", "module", "main"],
      conditions: ["browser", "import", "module"],
      resolveExtensions: [".tsx", ".ts", ".jsx", ".js", ".css", ".json"],
      preserveSymlinks: false,
      treeShaking: true,
      minify: false,
      sourcemap: false,
      legalComments: "none",
      charset: "utf8",
      write: false,
      metafile: true,
      logLevel: "silent",
      logOverride: { "unsupported-dynamic-import": "error", "unsupported-require-call": "error" },
      plugins: [{
        name: "uno-artifact-origins",
        setup(build) {
          build.onLoad({ filter: /.*/, namespace: "file" }, (args) => {
            const captured = capturedByOutput.get(args.path);
            if (captured === undefined) return;
            return { contents: captured.contents, loader: "js", resolveDir: path.dirname(captured.source) };
          });
          build.onResolve({ filter: /.*/ }, async (args) => {
            if (args.pluginData === skip) return;
            if (args.path === "#uno-runtime" || args.path.startsWith("#uno-runtime/")) {
              const destination = runtimeImports.get(args.path);
              if (destination === undefined) {
                return { errors: [{ text: `unknown Uno runtime import: ${args.path}` }] };
              }
              return build.resolve(destination, {
                importer: args.importer,
                namespace: "file",
                resolveDir: path.dirname(destination),
                kind: args.kind,
                pluginData: skip,
              });
            }
            // Exact file references can identify captured inputs even after their
            // original leaves disappear. esbuild owns every other resolution rule.
            const candidate = path.isAbsolute(args.path) || args.path.startsWith("./") || args.path.startsWith("../")
              ? path.resolve(args.resolveDir, args.path) : undefined;
            const destination = candidate === undefined ? undefined : capturedDestination({ candidate });
            const requested = destination !== undefined && destination !== candidate ? destination : args.path;
            const resolved = await build.resolve(requested, {
              importer: args.importer,
              namespace: args.namespace,
              resolveDir: args.resolveDir,
              kind: args.kind,
              pluginData: skip,
            });
            if (resolved.errors.length > 0) return resolved;
            if (resolved.external) return { errors: [{ text: `web artifact has an external dependency: ${args.path}` }] };
            if (resolved.namespace !== "file") return resolved;
            const canonicalDestination = capturedDestination({ candidate: resolved.path });
            if (canonicalDestination === resolved.path) return resolved;
            return build.resolve(canonicalDestination, {
              importer: args.importer,
              namespace: "file",
              resolveDir: path.dirname(canonicalDestination),
              kind: args.kind,
              pluginData: skip,
            });
          });
        },
      }],
    });
    for (const [output, artifact] of Object.entries(result.metafile.outputs)) {
      if (artifact.imports.some((dependency) => dependency.external)) {
        throw new Error(`assembled artifact is not closed: ${output}`);
      }
    }
    // Validate the complete build before creating deployment files.
    await mkdir(outputDir, { recursive: true });
    const deploymentRoot = await realpath(outputDir);
    if (contains({ root: artifactsRoot, candidate: deploymentRoot })
        || contains({ root: deploymentRoot, candidate: artifactsRoot })) {
      throw new Error("outputDir resolves into the compiler artifact directory through a symlink");
    }
    for (const artifact of result.outputFiles) {
      await mkdir(path.dirname(artifact.path), { recursive: true });
      const destinationDirectory = await realpath(path.dirname(artifact.path));
      if (!contains({ root: deploymentRoot, candidate: destinationDirectory })) {
        throw new Error(`deployment output escapes outputDir through a symlink: ${artifact.path}`);
      }
      await writeFile(artifact.path, artifact.contents, {
        flag: fileFlags.O_WRONLY | fileFlags.O_CREAT | fileFlags.O_TRUNC | fileFlags.O_NOFOLLOW,
      });
    }
    if (result.warnings.length > 0) {
      for (const message of await esbuild.formatMessages(result.warnings, { kind: "warning", color: false })) {
        console.warn(`uno web assets: ${message}`);
      }
    }
    return { entry: path.join(outputDir, entryOutput), inputs: Object.keys(result.metafile.inputs) };
  } catch (error) {
    console.error(`uno web assets (${manifestPath}): ${error.message}`);
    throw error;
  }
}
