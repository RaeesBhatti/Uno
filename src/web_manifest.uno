// Compiler-owned web artifact identities. JavaScript dependency discovery belongs
// to an optional packager; this contract records only checked Uno declarations.

import "uno:list" as list
import { type Bytes } from "uno:bytes"
import "file:./host_fs.uno" as hostFs
import "uno:string" as string
import "uno:schema" as schema
import "uno:json" as json
import "uno:codec" as codec
import { type Schema } from "uno:schema"
import { type DecodeError } from "uno:core"
import "file:./modules.uno" as modules
import { type LoadedModule, SourceImplementation } from "file:./modules.uno"
import "file:./util.uno" as util
import { Yes, No } from "file:./util.uno"
import { type Decl, DExtern, DExternTarget, ExternWeb, ExternImplementations } from "file:./ast.uno"

export type ManifestError = ManifestError(message: String)

/// Prepared file bytes and their declared artifact identity have one owner.
/// The private content field seals construction to dependency preparation.
export type ExternFile = ExternFile(source: String, output: String, private contents: Bytes)

type ExternBinding = ExternBinding(owner: Artifact, path: String, file: ExternFile)

export type Prepared = Prepared(
  private entry: ArtifactPath,
  private sourceRoot: String,
  private libraryRoot: String,
  private runtimeOutput: ArtifactPath,
  private modules: List<Artifact>,
  private externs: List<ExternBinding>,
)

type Format = | UnoWebV1
type ArtifactPath = ArtifactPath(value: String)
type Artifact = Artifact(source: String, output: ArtifactPath)
type Manifest = Manifest(
  format: Format,
  entry: ArtifactPath,
  sourceRoot: String,
  libraryRoot: String,
  runtimeOutput: ArtifactPath,
  modules: List<Artifact>,
  externs: List<Artifact>,
)

function decodeFormat(value: String): Result<Format, DecodeError> {
  return if (value == "uno-web-v1") {
    produce Ok(UnoWebV1)
  } else {
    produce Err(schema.decodeError(path: "", message: "unsupported web manifest format"))
  }
}

function encodeFormat(value: Format): String {
  let UnoWebV1 = value
  return "uno-web-v1"
}

function decodeArtifactPath(value: String): Result<ArtifactPath, DecodeError> {
  return match artifactPath(value: value) {
    Ok(path) => Ok(path),
    Err(error) => Err(schema.decodeError(path: "", message: error.message)),
  }
}

function encodeArtifactPath(value: ArtifactPath): String {
  return value.value
}

let formatSchema: Schema<Format> = schema.transform(
  from: schema.string, decode: decodeFormat, encode: encodeFormat,
)
let pathSchema: Schema<ArtifactPath> = schema.transform(
  from: schema.string, decode: decodeArtifactPath, encode: encodeArtifactPath,
)
let artifactSchema: Schema<Artifact> = schema.shape({
  source: schema.required(values: schema.string),
  output: schema.required(values: pathSchema),
})
let manifestSchema: Schema<Manifest> = schema.shape({
  format: schema.required(values: formatSchema),
  entry: schema.required(values: pathSchema),
  sourceRoot: schema.required(values: schema.string),
  libraryRoot: schema.required(values: schema.string),
  runtimeOutput: schema.required(values: pathSchema),
  modules: schema.required(values: schema.list(of: artifactSchema)),
  externs: schema.required(values: schema.list(of: artifactSchema)),
})
let manifestJson = json.codec(using: manifestSchema)

/// Serialize the exact checked graph with the same layout owner as emitted imports.
export function prepare(
  entryPath: String,
  sourceRoot: String,
  loaded: List<LoadedModule>,
): Result<Prepared, ManifestError> {
  let entry = try emittedPath(path: entryPath, entryPath: entryPath, sourceRoot: sourceRoot)
  let artifacts = try moduleArtifacts(loaded: loaded, entryPath: entryPath, sourceRoot: sourceRoot, acc: [])
  let hasEntry = match list.find(
    in: list.map(over: artifacts, transform: (artifact: Artifact) => artifact.output),
    item: entry,
  ) {
    Some(_) => true,
    None => false,
  }
  if (!hasEntry) {
    return Err(ManifestError(message: "web manifest entry must identify an emitted source module"))
  }
  let externs = try prepareExterns(loaded: loaded, entryPath: entryPath, sourceRoot: sourceRoot, acc: [])
  let runtime = try artifactPath(value: "runtime")
  try validateOutputs(remaining: artifacts, seen: [], runtime: runtime)
  try validateOutputs(
    remaining: list.map(over: uniqueExternFiles(bindings: externs, files: []), transform: (file: ExternFile) => Artifact(source: file.source, output: ArtifactPath(value: file.output))),
    seen: list.map(over: artifacts, transform: (artifact: Artifact) => artifact.output.value),
    runtime: runtime,
  )
  return Ok(Prepared(
    entry: entry,
    sourceRoot: sourceRoot,
    libraryRoot: modules.dirOf(path: modules.libraryPath(relative: "runtime")),
    runtimeOutput: runtime,
    modules: artifacts,
    externs: externs,
  ))
}

export function encode(prepared: Prepared): Result<String, ManifestError> {
  let manifest = Manifest(
    format: UnoWebV1,
    entry: prepared.entry,
    sourceRoot: prepared.sourceRoot,
    libraryRoot: prepared.libraryRoot,
    runtimeOutput: prepared.runtimeOutput,
    modules: prepared.modules,
    externs: list.map(over: externFiles(prepared: prepared), transform: (file: ExternFile) => Artifact(source: file.source, output: ArtifactPath(value: file.output))),
  )
  return match codec.encode(value: manifest, using: manifestJson) {
    Ok(value) => Ok(value + "\n"),
    Err(error) => Err(ManifestError(message: "web manifest " + error.path + ": " + error.message)),
  }
}

function artifactPath(value: String): Result<ArtifactPath, ManifestError> {
  if (value == "" || util.startsWith(s: value, prefix: "/") == Yes
    || util.contains(s: value, needle: "\\") == Yes || util.contains(s: value, needle: ":") == Yes) {
    return Err(ManifestError(message: "invalid relative web artifact path: " + value))
  }
  let normalized = try canonicalPath(path: "/" + value)
  if (normalized != "/" + value) {
    return Err(ManifestError(message: "web artifact path must be normalized and contained: " + value))
  }
  return Ok(ArtifactPath(value: value))
}

function canonicalPath(path: String): Result<String, ManifestError> {
  return match modules.canonicalRootPath(path: path) {
    Err(error) => Err(ManifestError(message: error.message)),
    Ok(value) => Ok(value),
  }
}

function emittedPath(
  path: String, entryPath: String, sourceRoot: String,
): Result<ArtifactPath, ManifestError> {
  return match modules.webModulePath(path: path, entryPath: entryPath, sourceRoot: sourceRoot) {
    Err(error) => Err(ManifestError(message: error.message)),
    Ok(value) => artifactPath(value: value),
  }
}

function moduleArtifacts(
  loaded: List<LoadedModule>, entryPath: String, sourceRoot: String, acc: List<Artifact>,
): Result<List<Artifact>, ManifestError> {
  return match loaded {
    [] => Ok(list.reverse(of: acc)),
    [module, ...rest] => {
      let next = if (module.webImplementation != SourceImplementation) {
        produce acc
      } else {
        let source = try canonicalPath(path: module.path)
        let output = try emittedPath(path: source, entryPath: entryPath, sourceRoot: sourceRoot)
        produce list.prepend(item: Artifact(source: source, output: output), onto: acc)
      }
      produce moduleArtifacts(loaded: rest, entryPath: entryPath, sourceRoot: sourceRoot, acc: next)
    },
  }
}

function prepareExterns(loaded: List<LoadedModule>, entryPath: String, sourceRoot: String, acc: List<ExternBinding>): Result<List<ExternBinding>, ManifestError> {
  return match loaded {
    [] => Ok(list.reverse(of: acc)),
    [module, ...rest] => {
      let next = if (module.webImplementation != SourceImplementation) { produce acc } else {
        let source = try canonicalPath(path: module.path)
        let output = try emittedPath(path: source, entryPath: entryPath, sourceRoot: sourceRoot)
        produce try declarationBindings(decls: module.module.decls, owner: Artifact(source: source, output: output), acc: acc)
      }
      produce prepareExterns(loaded: rest, entryPath: entryPath, sourceRoot: sourceRoot, acc: next)
    },
  }
}

function declarationBindings(decls: List<Decl>, owner: Artifact, acc: List<ExternBinding>): Result<List<ExternBinding>, ManifestError> {
  return match decls {
    [] => Ok(acc),
    [decl, ...rest] => {
      let path = match decl {
        DExtern(path: path, fns: [_, ..._], span: _) => Some(path),
        DExternTarget(path: path, target: ExternWeb, body: ExternImplementations([_, ..._]), span: _) => Some(path),
        _ => None,
      }
      let next = match path {
        None => acc,
        Some(path) => {
          let relative = try localExternPath(path: path)
          let source = try canonicalPath(path: modules.dirOf(path: owner.source) + "/" + relative)
          let directory = modules.dirOf(path: owner.output.value)
          let output = try artifactPath(value: if (directory == ".") { produce relative } else { produce directory + "/" + relative })
          let file = match existingFile(source: source, output: output.value, bindings: acc) {
            Some(file) => file,
            None => {
              let contents = try match hostFs.readBytes(file: source, maximumBytes: 16777216) {
                Err(error) => Err(ManifestError(message: "web extern `" + path + "` from `" + owner.source + "`: " + error.message)),
                Ok(contents) => Ok(contents),
              }
              produce ExternFile(source: source, output: output.value, contents: contents)
            },
          }
          produce list.prepend(item: ExternBinding(owner: owner, path: path, file: file), onto: acc)
        },
      }
      produce declarationBindings(decls: rest, owner: owner, acc: next)
    },
  }
}

function existingFile(source: String, output: String, bindings: List<ExternBinding>): Option<ExternFile> {
  return match bindings {
    [] => None,
    [binding, ...rest] => if (binding.file.source == source && binding.file.output == output) { produce Some(binding.file) } else { produce existingFile(source: source, output: output, bindings: rest) },
  }
}

/// Only captured declarations may supply emitted extern URLs. No path parsing
/// or filesystem lookup happens after preparation.
export function externImport(prepared: Prepared, sourcePath: String, path: String): Result<String, ManifestError> {
  return findExternImport(bindings: prepared.externs, sourcePath: sourcePath, path: path)
}

function findExternImport(bindings: List<ExternBinding>, sourcePath: String, path: String): Result<String, ManifestError> {
  return match bindings {
    [] => Err(ManifestError(message: "web extern declaration was not prepared: `" + path + "` from `" + sourcePath + "`")),
    [binding, ...rest] => if (binding.owner.source == sourcePath && binding.path == path) {
      let directory = modules.dirOf(path: binding.owner.output.value)
      produce Ok("./" + if (directory == ".") { produce binding.file.output } else { produce string.slice(of: binding.file.output, from: string.length(of: directory + "/"), to: string.length(of: binding.file.output)) })
    } else { produce findExternImport(bindings: rest, sourcePath: sourcePath, path: path) },
  }
}

export function externFiles(prepared: Prepared): List<ExternFile> {
  return uniqueExternFiles(bindings: prepared.externs, files: [])
}

function uniqueExternFiles(bindings: List<ExternBinding>, files: List<ExternFile>): List<ExternFile> {
  return match bindings {
    [] => list.reverse(of: files),
    [binding, ...rest] => uniqueExternFiles(bindings: rest, files: match list.find(in: files, item: binding.file) { Some(_) => files, None => list.prepend(item: binding.file, onto: files) }),
  }
}

export function externContents(file: ExternFile): Bytes {
  return file.contents
}

/// Closed compiler intrinsic map. Other declarations require a normalized
/// local .js/.mjs path; package/network/absolute/parent-relative imports have
/// no supported compiler dependency contract.
function localExternPath(path: String): Result<String, ManifestError> {
  let mapped = match path {
    "rt:compiler/int" => "./int_shim.mjs",
    "rt:compiler/float" => "./float_shim.mjs",
    "rt:compiler/string" => "./string_shim.mjs",
    "rt:compiler/u32" => "./u32_shim.mjs",
    "rt:compiler/identity" => "./identity_shim.mjs",
    "rt:compiler/memory" => "./storage_shim.mjs",
    "rt:compiler/bytes" | "rt:uno/bytes" => "./bytes_shim.mjs",
    "rt:uno/list" => "./list_shim.mjs",
    "rt:uno/fixed_int" => "./internal/fixed_int_shim.mjs",
    _ => path,
  }
  if (util.startsWith(s: mapped, prefix: "./") == No) {
    return Err(ManifestError(message: "unsupported web extern specifier `" + path + "`; expected a known intrinsic or normalized ./ local module"))
  }
  let relative = string.slice(of: mapped, from: 2, to: string.length(of: mapped))
  if (util.contains(s: relative, needle: "?") == Yes || util.contains(s: relative, needle: "#") == Yes || util.contains(s: relative, needle: "%") == Yes
    || (util.endsWith(s: relative, suffix: ".js") == No && util.endsWith(s: relative, suffix: ".mjs") == No)) {
    return Err(ManifestError(message: "web extern must be a normalized URL-safe ./ .js or .mjs file: `" + path + "`"))
  }
  try rejectExternControls(path: relative, at: 0)
  let normalized = try match artifactPath(value: relative) {
    Err(error) => Err(ManifestError(message: "web extern `" + path + "`: " + error.message)),
    Ok(value) => Ok(value),
  }
  return Ok(normalized.value)
}

function rejectExternControls(path: String, at: Int): Result<void, ManifestError> {
  if (at == string.length(of: path)) { return Ok(void) }
  let code = string.firstUtf8Byte(of: util.charAt(s: path, i: at))
  if (code < 32 || code == 127) { return Err(ManifestError(message: "web extern path contains a URL control character")) }
  return rejectExternControls(path: path, at: match at + 1 { Ok(value) => value, Err(_) => panic("web extern path length overflow") })
}

function validateOutputs(remaining: List<Artifact>, seen: List<String>, runtime: ArtifactPath): Result<void, ManifestError> {
  return match remaining {
    [] => Ok(void),
    [artifact, ...rest] => {
      let output = artifact.output.value
      produce if (output == runtime.value || util.startsWith(s: output, prefix: runtime.value + "/") == Yes) {
        produce Err(ManifestError(message: "web artifact collides with runtime: " + output))
      } else {
        try rejectOutputCollision(output: output, seen: seen)
        produce validateOutputs(remaining: rest, seen: list.prepend(item: output, onto: seen), runtime: runtime)
      }
    },
  }
}

function rejectOutputCollision(output: String, seen: List<String>): Result<void, ManifestError> {
  return match seen {
    [] => Ok(void),
    [other, ...rest] => if (output == other
      || util.startsWith(s: output, prefix: other + "/") == Yes
      || util.startsWith(s: other, prefix: output + "/") == Yes) {
      produce Err(ManifestError(message: "colliding web artifact outputs: " + output + " and " + other))
    } else {
      produce rejectOutputCollision(output: output, seen: rest)
    },
  }
}
