# Optional web asset assembly

The Uno compiler emits checked ESM, directly declared extern shims, its portable
runtime, and `uno-web.json`. `@uno/dev` is an optional Node tool that assembles
those intermediate artifacts with esbuild 0.28.2. The compiler has no npm
dependency. Application frameworks and development tools belong in optional
packages alongside this one.

Install this package's pinned dependency and pass every build choice explicitly:

```sh
npm ci --prefix packages/dev
node packages/dev/cli.mjs target/web/uno-web.json target/deploy app.mjs es2022
```

For another build tool, call its named configuration API:

```js
import { assembleWeb } from "../../packages/dev/web.mjs";

const { entry, inputs } = await assembleWeb({
  manifestPath: "/absolute/path/to/compiler-output/uno-web.json",
  outputDir: "/absolute/path/to/deploy",
  entryOutput: "app.mjs",
  target: ["es2022"],
});
```

`manifestPath` and `outputDir` must be normalized absolute paths. The deployment
directory must be separate from the compiler output. `entryOutput` is a contained
relative path. `target` is an explicit nonempty esbuild target list. The result
contains the deployable ESM entry and esbuild's actual input module identities.
Serve the deployment entry from the application's HTML; the compiler directory
is an intermediate build product.

The compiler owns the versioned `uno-web-v1` contract in
`src/web_manifest.uno`. It uses the canonical Uno schema, JSON and codec APIs:

| Field | Meaning |
| --- | --- |
| `format` | Exactly `uno-web-v1` |
| `entry` | Emitted entry path, relative to the manifest directory |
| `sourceRoot` | Compiler's absolute source root snapshot |
| `libraryRoot` | Compiler's absolute validated Uno library origin |
| `runtimeOutput` | Portable runtime directory, relative to the manifest directory |
| `modules` | Checked emitted Uno module `{source, output}` identities |
| `externs` | Declared local JavaScript shim `{source, output}` identities |

The packager validates the contract's version, fields, identities and artifact
paths before building. Declared shims are loaded from the bytes captured in the
compiler output; their imports resolve relative to their original directories.
References to other captured shims and source runtime modules select the
matching emitted artifacts, including when the original leaves were removed.
Duplicate captures of one source share module identity and must have identical
bytes. Optional packages import `#uno-runtime`, `#uno-runtime/core`,
`#uno-runtime/dict`, and `#uno-runtime/identity`; the private root `package.json` import map defines this
small runtime API for direct Node source tests. Assembly resolves the same
specifiers against `runtimeOutput`, so a relocated `libraryRoot` selects one
runtime owner. Undeclared runtime subpaths fail explicitly. esbuild owns
JavaScript parsing and dependency resolution. Transitive
imports and literal dynamic imports enter the bundle without copying entire
source directories. Nonliteral dynamic imports and unresolved/external imports
fail; undeclared runtime-loaded assets are outside this module contract.

The deployable ESM preserves public entry exports. It contains the reachable
module graph, including a single portable runtime identity. The source and
intermediate compiler output and source origin directories must remain available
during assembly. Original Uno and captured shim files need not remain.
Uncaptured transitive dependencies remain assembly inputs and must be available;
changes to those inputs affect assembly. Sources can be removed after a
successful build. Failures log manifest and dependency context
and reject the API promise; the CLI exits with code 2.
Deployment writes reject symlinks escaping the explicit output directory and
replace regular output files when rebuilding. The Node tool requires a POSIX
host's `O_NOFOLLOW` file flag.

Run real esbuild assembly tests with `npm test --prefix packages/dev`. These use
static ESM contract fixtures and a production browser crypto shim; they verify
transitive closure, runtime module identity, execution after source removal, and
rejection of invalid manifests/dependencies. Compiler integration tests should
additionally compile applications with a runnable current compiler.

For package-dependent ECMAScript fixtures, the test harness can explicitly
assemble before invoking `main`:

```sh
node tests/web-esm-runner.mjs --assemble \
  /absolute/compiler-output/uno-web.json /absolute/deployment fixture.mjs es2022
```

Its ordinary emitted-module mode stays available for standard-library fixtures
that need no optional package assembly.
