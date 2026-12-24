// Content-addressed cache of linked `uno run` binaries (R-RUN-CACHE).
//
// A source-graph manifest validates source/tool/library identities before the
// front end. On a source miss the existing IR/C link cache can still skip
// clang. R-SOURCE-CACHE describes the manifest protocol and input audit.
//
// Layout under the explicit root:
//   entries/<key>.bin     linked executable
//   entries/<key>.sha256  SHA-256 of that executable, checked before every use
//   work/run.XXXXXX       one build directory per invocation, always removed
// Entries are published by rename, so concurrent writers never expose a
// partial binary; a digest mismatch is reported and the entry is rebuilt.

import "uno:list"
import { Keep, Drop } from "uno:core"
import "uno:string"
import "uno:int"
import "uno:bytes" as bytes
import { type Bytes } from "uno:bytes"
import "posix:path" as hostPath
import "file:./modules.uno" as modules
import { type SourceOverlay } from "file:./modules.uno"
import { type NativeCacheTools, type PreparedNative } from "file:./pipeline.uno"
import "posix:io"
import "posix:process"
import {
  type RunInput, Capture, Exited, InheritEnvironment, InheritWorkingDirectory,
  RunClosedInput, RunInput, RunRequest,
} from "posix:process"
import { Present, Missing } from "posix:fs"
import "file:./host_fs.uno" as hostFs
import "file:./util.uno" as util
import { type Pred, Yes, No } from "file:./util.uno"
import "file:./pipeline.uno" as pipeline
import { type NativeBuildInputs, type NativeProfile } from "file:./pipeline.uno"

export type CacheError = CacheError(message: String)

/// An opened cache root. Construction is sealed to `open`.
export type RunCache = RunCache(private root: String, private hasher: Hasher)

export type CacheKey = CacheKey(private digest: String)

/// Bounded number of retained binaries; the least recently used are evicted.
let maximumEntries: Int = 32

/// Stale work directories older than this belong to interrupted runs.
let staleWorkMinutes: String = "+120"

type Hasher = Hasher(program: String, prefix: List<String>)

/// Open (creating) the cache at an explicit root and remove work directories
/// left behind by interrupted runs.
export function open(root: String): Result<RunCache, CacheError> {
  if (util.startsWith(s: root, prefix: "/") == No) {
    return Err(CacheError(message: "run cache root must be an absolute path: " + root))
  }
  let hasher = try resolveHasher(candidates: [
    Hasher(program: "/usr/bin/sha256sum", prefix: ["-b"]),
    Hasher(program: "/bin/sha256sum", prefix: ["-b"]),
    Hasher(program: "/usr/bin/shasum", prefix: ["-a", "256", "-b"]),
  ])
  try runEffect(program: "mkdir", arguments: ["-p", "--", root + "/entries", root + "/work"], input: RunClosedInput, operation: "create run cache " + root)
  try runEffect(program: "find", arguments: [
    root + "/work", "-mindepth", "1", "-maxdepth", "1", "-name", "run.*",
    "-mmin", staleWorkMinutes, "-exec", "rm", "-rf", "--", "{}", "+",
  ], input: RunClosedInput, operation: "remove stale run directories in " + root + "/work")
  return Ok(RunCache(root: root, hasher: hasher))
}

function resolveHasher(candidates: List<Hasher>): Result<Hasher, CacheError> {
  return match candidates {
    [] => Err(CacheError(message: "no SHA-256 tool found (looked for /usr/bin/sha256sum, /bin/sha256sum, /usr/bin/shasum)")),
    [candidate, ...rest] => match hostFs.presence(file: candidate.program) {
      Err(error) => Err(CacheError(message: "cannot inspect " + candidate.program + ": " + error.message)),
      Ok(Present) => Ok(candidate),
      Ok(Missing) => resolveHasher(candidates: rest),
    },
  }
}

/// Create this invocation's private build directory beneath the cache root.
export function createWorkDirectory(cache: RunCache): Result<String, CacheError> {
  let output = try runTool(program: "mktemp", arguments: ["-d", cache.root + "/work/run.XXXXXX"], input: RunClosedInput, operation: "create run directory")
  let directory = firstLine(text: output)
  if (util.startsWith(s: directory, prefix: cache.root + "/work/run.") == No) {
    return Err(CacheError(message: "mktemp returned an unexpected run directory: " + inspect(output)))
  }
  return Ok(directory)
}

/// Remove a build directory created by `createWorkDirectory`.
export function removeWorkDirectory(cache: RunCache, directory: String): Result<void, CacheError> {
  if (util.startsWith(s: directory, prefix: cache.root + "/work/run.") == No) {
    return Err(CacheError(message: "refusing to remove a directory outside the run cache: " + directory))
  }
  try runEffect(program: "rm", arguments: ["-rf", "--", directory], input: RunClosedInput, operation: "remove run directory " + directory)
  return Ok(void)
}

/// Key every input that determines the linked binary.
export function key(cache: RunCache, inputs: NativeBuildInputs, profile: NativeProfile): Result<CacheKey, CacheError> {
  let dependencies = try runTool(program: inputs.clang, arguments: inputs.dependencyArguments, input: RunClosedInput, operation: "list adapter C header dependencies")
  let headers = try dependencyPaths(rule: dependencies)
  let digests = try runTool(
    program: cache.hasher.program,
    arguments: appendAll(values: cache.hasher.prefix, onto: list.prepend(item: "--", onto: appendAll(values: inputs.sources, onto: appendAll(values: headers, onto: [inputs.opt, inputs.clang])))),
    input: RunClosedInput,
    operation: "hash run cache inputs",
  )
  let environment = try inheritedEnvironment()
  let material = "uno-native-run-cache-v1\n"
    + environment
    + "profile=" + pipeline.nativeProfileName(profile: profile) + "\n"
    + "target=" + inputs.triple + "\n"
    + "units=" + int.toString(of: inputs.units) + "\n"
    + "clang=" + inputs.clang + "\n"
    + "opt=" + inputs.opt + "\n"
    + "arguments=" + normalizeDirectory(text: util.join(parts: inputs.linkArguments, sep: "\u{1F}"), directory: inputs.directory) + "\n"
    + normalizeDirectory(text: digests, directory: inputs.directory)
  let digest = try runTool(program: cache.hasher.program, arguments: cache.hasher.prefix, input: RunInput(bytes: bytes.fromUtf8(of: material)), operation: "hash run cache key")
  return Ok(CacheKey(digest: try hexDigest(line: digest)))
}

/// A verified cached binary for `key`, or None. A corrupt entry is reported,
/// removed and treated as absent; it is never executed.
export function lookup(cache: RunCache, key: CacheKey): Result<Option<String>, CacheError> {
  let binary = entryBinary(cache: cache, key: key)
  let digestFile = entryDigest(cache: cache, key: key)
  let present = try both(left: binary, right: digestFile)
  if (!present) {
    return Ok(None)
  }
  let recorded = try match hostFs.readText(file: digestFile, maximumBytes: 256) {
    Err(error) => Err(CacheError(message: "read run cache digest " + digestFile + ": " + error.message)),
    Ok(text) => Ok(firstLine(text: text)),
  }
  let actual = try hexDigest(line: try runTool(program: cache.hasher.program, arguments: appendAll(values: cache.hasher.prefix, onto: ["--", binary]), input: RunClosedInput, operation: "hash cached binary"))
  if (recorded != actual) {
    io.eprint(message: "warning: run cache entry " + binary + " does not match its recorded SHA-256; removing it and rebuilding")
    try runEffect(program: "rm", arguments: ["-f", "--", binary, digestFile], input: RunClosedInput, operation: "remove corrupt run cache entry")
    return Ok(None)
  }
  // Refresh the entry's use time for least-recently-used eviction.
  try runEffect(program: "touch", arguments: ["--", binary], input: RunClosedInput, operation: "mark run cache entry used")
  return Ok(Some(binary))
}

/// Publish a freshly linked binary under `key` and return its cached path.
export function store(cache: RunCache, key: CacheKey, binary: String): Result<String, CacheError> {
  let staged = firstLine(text: try runTool(program: "mktemp", arguments: [cache.root + "/entries/staging.XXXXXX"], input: RunClosedInput, operation: "stage run cache entry"))
  try runEffect(program: "cp", arguments: ["--", binary, staged], input: RunClosedInput, operation: "stage run cache binary")
  try runEffect(program: "chmod", arguments: ["755", "--", staged], input: RunClosedInput, operation: "mark run cache binary executable")
  let digest = try hexDigest(line: try runTool(program: cache.hasher.program, arguments: appendAll(values: cache.hasher.prefix, onto: ["--", staged]), input: RunClosedInput, operation: "hash staged binary"))
  let stagedDigest = staged + ".sha256"
  try match hostFs.writeText(file: stagedDigest, contents: digest + "\n") {
    Err(error) => Err(CacheError(message: "write run cache digest: " + error.message)),
    Ok(_) => Ok(void),
  }
  let target = entryBinary(cache: cache, key: key)
  // Rename is atomic; the digest is checked against the binary on every use.
  try runEffect(program: "mv", arguments: ["-f", "--", stagedDigest, entryDigest(cache: cache, key: key)], input: RunClosedInput, operation: "publish run cache digest")
  try runEffect(program: "mv", arguments: ["-f", "--", staged, target], input: RunClosedInput, operation: "publish run cache binary")
  try evict(cache: cache)
  return Ok(target)
}

function evict(cache: RunCache): Result<void, CacheError> {
  let listing = try runTool(program: "ls", arguments: ["-1t", "--", cache.root + "/entries"], input: RunClosedInput, operation: "list run cache entries")
  let binaries = binaryEntries(names: splitOn(text: listing, separator: "\n"), acc: [])
  return evictBeyond(cache: cache, names: binaries, kept: 0)
}

function binaryEntries(names: List<String>, acc: List<String>): List<String> {
  return match names {
    [] => list.reverse(of: acc),
    [name, ...rest] => binaryEntries(names: rest, acc: if ((util.endsWith(s: name, suffix: ".bin") == Yes || util.contains(s: name, needle: ".graph.") == Yes)) {
      produce list.prepend(item: name, onto: acc)
    } else {
      produce acc
    }),
  }
}

function evictBeyond(cache: RunCache, names: List<String>, kept: Int): Result<void, CacheError> {
  return match names {
    [] => Ok(void),
    [name, ...rest] => if (kept < maximumEntries) {
      produce evictBeyond(cache: cache, names: rest, kept: match kept + 1 { Ok(value) => value, Err(_) => kept })
    } else {
      if (util.contains(s: name, needle: ".graph.") == Yes) {
        let context = firstLine(text: replaceAll(text: name, find: ".graph.", with: "\n"))
        let index = cache.root + "/entries/" + context + ".manifest"
        match hostFs.readText(file: index, maximumBytes: 16777216) {
          Ok(text) => if (util.contains(s: text, needle: "\n" + cache.root + "/entries/" + name + "\n") == Yes) {
            try runEffect(program: "rm", arguments: ["-f", "--", index], input: RunClosedInput, operation: "evict source cache manifest")
          },
          Err(error) => io.eprint(message: "warning: source cache eviction: " + error.message),
        }
        try runEffect(program: "rm", arguments: ["-rf", "--", cache.root + "/entries/" + name], input: RunClosedInput, operation: "evict source cache generation " + name)
      } else {
        let stem = string.slice(of: name, from: 0, to: match string.length(of: name) - 4 { Ok(value) => value, Err(_) => string.length(of: name) })
        try runEffect(program: "rm", arguments: ["-f", "--", cache.root + "/entries/" + name, cache.root + "/entries/" + stem + ".sha256"], input: RunClosedInput, operation: "evict run cache entry " + name)
      }
      produce evictBeyond(cache: cache, names: rest, kept: kept)
    },
  }
}

function entryBinary(cache: RunCache, key: CacheKey): String {
  return cache.root + "/entries/" + key.digest + ".bin"
}

function entryDigest(cache: RunCache, key: CacheKey): String {
  return cache.root + "/entries/" + key.digest + ".sha256"
}

function both(left: String, right: String): Result<Bool, CacheError> {
  let first = try presence(file: left)
  let second = try presence(file: right)
  return Ok(first && second)
}

function presence(file: String): Result<Bool, CacheError> {
  return match hostFs.presence(file: file) {
    Err(error) => Err(CacheError(message: "inspect run cache file " + file + ": " + error.message)),
    Ok(Present) => Ok(true),
    Ok(Missing) => Ok(false),
  }
}

/// Paths from a clang `-M` make rule. Escaped spaces cannot be represented
/// unambiguously here, so they are rejected instead of guessed.
function dependencyPaths(rule: String): Result<List<String>, CacheError> {
  if (util.contains(s: rule, needle: "\\ ") == Yes) {
    return Err(CacheError(message: "header dependency paths containing spaces are not supported by the run cache"))
  }
  return Ok(dependencyWords(words: splitOn(text: replaceAll(text: replaceAll(text: rule, find: "\\\n", with: " "), find: "\n", with: " "), separator: " "), acc: []))
}

function dependencyWords(words: List<String>, acc: List<String>): List<String> {
  return match words {
    [] => list.reverse(of: acc),
    [word, ...rest] => dependencyWords(words: rest, acc: if (word == "" || util.endsWith(s: word, suffix: ":") == Yes) {
      produce acc
    } else {
      produce list.prepend(item: word, onto: acc)
    }),
  }
}

function normalizeDirectory(text: String, directory: String): String {
  return replaceAll(text: text, find: directory, with: "@RUN")
}

function hexDigest(line: String): Result<String, CacheError> {
  let first = firstLine(text: line)
  try requireHexDigest(line: first)
  return Ok(string.slice(of: first, from: 0, to: 64))
}

/// Require `line` to start with 64 hexadecimal digits.
function requireHexDigest(line: String): Result<void, CacheError> {
  if (string.length(of: line) < 64 || isHex(text: string.slice(of: line, from: 0, to: 64), at: 0) == No) {
    return Err(CacheError(message: "unexpected SHA-256 tool output: " + inspect(line)))
  }
  return Ok(void)
}

function isHex(text: String, at: Int): Pred {
  if (at == string.length(of: text)) {
    return Yes
  }
  let ch = util.charAt(s: text, i: at)
  if (util.contains(s: "0123456789abcdef", needle: ch) == No) {
    return No
  }
  return isHex(text: text, at: match at + 1 { Ok(value) => value, Err(_) => at })
}

function firstLine(text: String): String {
  return match splitOn(text: text, separator: "\n") {
    [] => "",
    [first, ..._] => first,
  }
}

/// Split on a separator; empty segments are retained. An empty separator occurs
/// nowhere, so the whole text is the only segment.
function splitOn(text: String, separator: String): List<String> {
  if (
    string.utf8ByteLength(of: text) == string.length(of: text)
    && string.utf8ByteLength(of: separator) == string.length(of: separator)
  ) {
    let textBytes = bytes.fromUtf8(of: text)
    let sepBytes = bytes.fromUtf8(of: separator)
    let sepLen = bytes.length(of: sepBytes)
    if (sepLen == 0) {
      return [text]
    }
    return splitAsciiFrom(
      text: text,
      textBytes: textBytes,
      sepBytes: sepBytes,
      sepLen: sepLen,
      total: bytes.length(of: textBytes),
      start: 0,
      acc: [],
    )
  }
  return splitFrom(text: text, separator: separator, start: 0, acc: [])
}

function splitAsciiFrom(
  text: String,
  textBytes: Bytes,
  sepBytes: Bytes,
  sepLen: Int,
  total: Int,
  start: Int,
  acc: List<String>,
): List<String> {
  return match bytes.indexOf(in: textBytes, needle: sepBytes, from: start) {
    None => list.reverse(of: list.prepend(item: string.slice(of: text, from: start, to: total), onto: acc)),
    Some(found) => splitAsciiFrom(
      text: text,
      textBytes: textBytes,
      sepBytes: sepBytes,
      sepLen: sepLen,
      total: total,
      start: advance(index: found, by: sepLen),
      acc: list.prepend(item: string.slice(of: text, from: start, to: found), onto: acc),
    ),
  }
}

function splitFrom(text: String, separator: String, start: Int, acc: List<String>): List<String> {
  return match indexFrom(text: text, needle: separator, at: start) {
    None => list.reverse(of: list.prepend(item: string.slice(of: text, from: start, to: string.length(of: text)), onto: acc)),
    Some(found) => splitFrom(
      text: text,
      separator: separator,
      start: advance(index: found, by: string.length(of: separator)),
      acc: list.prepend(item: string.slice(of: text, from: start, to: found), onto: acc),
    ),
  }
}

function replaceAll(text: String, find: String, with: String): String {
  return util.join(parts: splitOn(text: text, separator: find), sep: with)
}

function indexFrom(text: String, needle: String, at: Int): Option<Int> {
  let width = string.length(of: needle)
  let total = string.length(of: text)
  if (width == 0 || advance(index: at, by: width) > total) {
    return None
  }
  if (string.slice(of: text, from: at, to: advance(index: at, by: width)) == needle) {
    return Some(at)
  }
  return indexFrom(text: text, needle: needle, at: advance(index: at, by: 1))
}

function advance(index: Int, by: Int): Int {
  return match index + by {
    Ok(value) => value,
    Err(_) => index,
  }
}

function appendAll(values: List<String>, onto: List<String>): List<String> {
  return match values {
    [] => onto,
    [value, ...rest] => list.prepend(item: value, onto: appendAll(values: rest, onto: onto)),
  }
}

/// Run one bounded host tool for its effect; what it prints on success is only
/// progress text.
function runEffect(program: String, arguments: List<String>, input: RunInput, operation: String): Result<void, CacheError> {
  return match runTool(program: program, arguments: arguments, input: input, operation: operation) {
    Err(error) => Err(error),
    Ok(_) => Ok(void),
  }
}

/// Run one bounded host tool and require exit status 0; return its stdout.
function runTool(program: String, arguments: List<String>, input: RunInput, operation: String): Result<String, CacheError> {
  let command = try match process.command(program: program, arguments: arguments) {
    Err(error) => Err(CacheError(message: operation + ": " + program + ": " + error.message)),
    Ok(value) => Ok(value),
  }
  let timeout = try match process.runTimeout(milliseconds: 120000) {
    Err(error) => Err(CacheError(message: operation + ": " + error.message)),
    Ok(value) => Ok(value),
  }
  let limit = try match process.outputLimit(bytes: 16777216) {
    Err(error) => Err(CacheError(message: operation + ": " + error.message)),
    Ok(value) => Ok(value),
  }
  let capture = try match process.run(request: RunRequest(
    command: command, environment: InheritEnvironment, workingDirectory: InheritWorkingDirectory,
    input: input, timeout: timeout, stdoutLimit: limit, stderrLimit: limit,
  )) {
    Err(error) => Err(CacheError(message: operation + ": " + program + ": " + error.message)),
    Ok(=outcome) => match process.completedCapture(outcome: outcome, operation: "uno.runCache " + operation) {
      Err(error) => Err(CacheError(message: operation + ": " + error.message)),
      Ok(value) => Ok(value),
    },
  }
  return match capture {
    Capture(Exited(0), stdout, _) => match bytes.toUtf8(of: stdout) {
      Some(text) => Ok(text),
      None => Err(CacheError(message: operation + ": tool output is not UTF-8")),
    },
    Capture(status, _, stderr) => Err(CacheError(message: operation + ": " + program + " failed: " + inspect(status) + ": " + outputText(contents: stderr))),
  }
}

function outputText(contents: Bytes): String {
  return match bytes.toUtf8(of: contents) {
    Some(text) => text,
    None => "<" + int.toString(of: bytes.length(of: contents)) + " non-UTF-8 bytes>",
  }
}

// Source-graph cache. A sealed manifest points at one immutable generation.
// The manifest is published last, by rename; concurrent builds never combine
// one generation's source hashes with another generation's artifacts.
export type SourceKey = SourceKey(private digest: String, private tools: NativeCacheTools, private source: String, private profile: NativeProfile)

/// Resolve and hash identities without loading, parsing or checking a module.
export function sourceKey(cache: RunCache, source: String, profile: NativeProfile, tools: NativeCacheTools): Result<SourceKey, CacheError> {
  let compiler = try match hostPath.executablePath() {
    Err(error) => Err(CacheError(message: "locate compiler: " + error.message)),
    Ok(path) => Ok(hostPath.display(path: path)),
  }
  let library = try match modules.libraryRoot() {
    Err(error) => Err(CacheError(message: "locate library: " + error.message)),
    Ok(value) => Ok(value),
  }
  let cwd = try match hostPath.currentDirectory(unused: 0) {
    Err(error) => Err(CacheError(message: "locate working directory: " + error.message)),
    Ok(path) => Ok(hostPath.display(path: path)),
  }
  let libraryFiles = try treeFiles(directory: library)
  let identities = try hashFiles(cache: cache, files: appendAll(values: [compiler, tools.opt, tools.clang], onto: libraryFiles))
  let environment = try inheritedEnvironment()
  let material = "uno-source-cache-v1\n" + inspect(source) + "\n" + inspect(cwd) + "\n"
    + inspect(library) + "\n" + tools.triple + "\n" + int.toString(of: tools.processors) + "\n" + pipeline.nativeProfileName(profile: profile) + "\n"
    + environment + identities
  return Ok(SourceKey(digest: try hashText(cache: cache, contents: material), tools: tools, source: source, profile: profile))
}

// Compiler reads and inherited toolchain inputs beyond the ones that select
// generated code. See R-SOURCE-CACHE.
let compilationVariables: List<String> = [
  "UNO_LIB", "UNO_OPT_BIN", "UNO_CLANG_BIN", "UNO_TARGET_TRIPLE", "PATH",
  "UNO_NO_MOD_CACHE", "UNO_VERIFY_IR",
  "CPATH", "C_INCLUDE_PATH", "CPLUS_INCLUDE_PATH", "OBJC_INCLUDE_PATH", "LIBRARY_PATH",
  "SOURCE_DATE_EPOCH", "LANG", "LC_ALL", "LC_CTYPE", "TMPDIR", "ZERO_AR_DATE",
]

function inheritedEnvironment(): Result<String, CacheError> {
  let codegen = try environmentOf(names: pipeline.codegenVariables)
  return Ok(codegen + try environmentOf(names: compilationVariables))
}

function environmentOf(names: List<String>): Result<String, CacheError> {
  return match pipeline.compilationEnvironment(names: names) {
    Ok(settings) => Ok(settings),
    Err(error) => Err(CacheError(message: error.message)),
  }
}

/// Return a private copy only after validating the complete manifest and all
/// inputs/artifacts. Cache I/O or corruption is reported and rebuilt.
export function sourceLookup(cache: RunCache, key: SourceKey, directory: String, stem: String): Result<Option<String>, CacheError> {
  let index = cache.root + "/entries/" + key.digest + ".manifest"
  return match presence(file: index) {
    Ok(false) => Ok(None),
    Err(error) => { io.eprint(message: "warning: source cache: " + error.message + "; rebuilding") produce Ok(None) },
    Ok(true) => match readSourceEntry(cache: cache, key: key, index: index, directory: directory, stem: stem) {
      Err(error) => {
        io.eprint(message: "warning: source cache: " + error.message + "; rebuilding")
        try removeWorkDirectory(cache: cache, directory: directory)
        try runEffect(program: "mkdir", arguments: ["-p", "--", directory], input: RunClosedInput, operation: "recreate native work directory after cache miss")
        produce Ok(None)
      },
      Ok(value) => Ok(value),
    },
  }
}

type ManifestEnvelope = ManifestEnvelope(seal: String, bundle: String, binary: String, records: List<String>)
type ManifestRecords = ManifestRecords(inputs: String, artifacts: String)

function readSourceEntry(cache: RunCache, key: SourceKey, index: String, directory: String, stem: String): Result<Option<String>, CacheError> {
  let text = try match hostFs.readText(file: index, maximumBytes: 16777216) {
    Err(error) => Err(CacheError(message: "read manifest " + index + ": " + error.message)),
    Ok(value) => Ok(value),
  }
  let envelope = try match splitOn(text: text, separator: "\n") {
    [seal, bundle, binary, ...rest] => Ok(ManifestEnvelope(seal: seal, bundle: bundle, binary: binary, records: rest)),
    _ => Err(CacheError(message: "invalid manifest: " + index)),
  }
  let body = util.join(parts: list.prepend(item: envelope.bundle, onto: list.prepend(item: envelope.binary, onto: envelope.records)), sep: "\n")
  if (envelope.seal != "uno-source-cache-v1 " + (try hashText(cache: cache, contents: body))) {
    return Err(CacheError(message: "manifest checksum mismatch: " + index))
  }
  let bundle = envelope.bundle
  let binary = envelope.binary
  if (util.startsWith(s: binary, prefix: cache.root + "/entries/") == No || util.endsWith(s: binary, suffix: ".bin") == No || util.contains(s: binary, needle: "/../") == Yes) {
    return Err(CacheError(message: "invalid source cache binary path"))
  }
  let prefix = cache.root + "/entries/" + key.digest + ".graph."
  if (util.startsWith(s: bundle, prefix: prefix) == No
    || string.length(of: bundle) != advance(index: string.length(of: prefix), by: 6)
    || util.contains(s: string.slice(of: bundle, from: string.length(of: prefix), to: string.length(of: bundle)), needle: "/") == Yes) {
    return Err(CacheError(message: "invalid manifest generation: " + index))
  }
  let records = try match splitOn(text: util.join(parts: envelope.records, sep: "\n"), separator: "--artifacts--\n") {
    [inputs, artifacts] => Ok(ManifestRecords(inputs: inputs, artifacts: artifacts)),
    _ => Err(CacheError(message: "invalid manifest sections: " + index)),
  }
  let files = try digestPaths(records: records.inputs)
  let current = try hashFiles(cache: cache, files: files)
  if (records.inputs != current) { return Ok(None) }
  let artifactFiles = try digestPaths(records: records.artifacts)
  try requireArtifactPaths(files: artifactFiles, bundle: bundle)
  let actualArtifacts = try hashFiles(cache: cache, files: artifactFiles)
  if (actualArtifacts != records.artifacts) { return Err(CacheError(message: "artifact does not match its recorded SHA-256: " + bundle)) }
  // Preprocessing catches new shadowing headers in include search directories.
  let headers = try sourceHeaders(tools: key.tools, adapter: bundle + "/" + stem + ".extern.c")
  let headerDigests = try hashFiles(cache: cache, files: headers)
  if (util.endsWith(s: records.inputs, suffix: headerDigests) == No) { return Ok(None) }
  try runEffect(program: "cp", arguments: ["-R", "--", bundle + "/.", directory], input: RunClosedInput, operation: "restore source cache artifacts")
  // Validate the copy too: eviction cannot turn a partial copy into a hit.
  let copiedRecords = replaceAll(text: records.artifacts, find: bundle + "/", with: directory + "/")
  let copied = try hashFiles(cache: cache, files: try digestPaths(records: copiedRecords))
  if (copied != copiedRecords) { return Err(CacheError(message: "restored source cache artifact checksum mismatch")) }
  if (!(try presence(file: directory + "/" + stem)) || !(try presence(file: directory + "/uno-native.json"))) {
    return Err(CacheError(message: "source cache binary or native manifest is missing"))
  }
  try runEffect(program: "touch", arguments: ["--", bundle], input: RunClosedInput, operation: "mark source cache entry used")
  return Ok(Some(binary))
}

/// Publish only when on-disk source bytes still equal the checked snapshots.
/// An edit during compilation makes this build uncacheable, never a false hit.
export function sourceStore(cache: RunCache, key: SourceKey, prepared: PreparedNative, profile: NativeProfile, directory: String, binary: String): Result<void, CacheError> {
  let refreshed = try sourceKey(cache: cache, source: key.source, profile: key.profile, tools: key.tools)
  if (refreshed.digest != key.digest) {
    io.eprint(message: "warning: source cache: compiler or library identity changed during compilation; result will not be cached")
    return Ok(void)
  }
  let snapshots = pipeline.nativeSourceSnapshots(prepared: prepared)
  if (snapshotsMatchDisk(snapshots: snapshots) == No) {
    io.eprint(message: "warning: source cache: sources changed during compilation; result will not be cached")
    return Ok(void)
  }
  let diskRecords = try hashFiles(cache: cache, files: list.map(over: snapshots, transform: (snapshot: SourceOverlay) => snapshot.path))
  if (snapshotsMatchDisk(snapshots: snapshots) == No) {
    io.eprint(message: "warning: source cache: sources changed during compilation; result will not be cached")
    return Ok(void)
  }
  let sourceRecords = diskRecords
  let binaryRecords = try hashFiles(cache: cache, files: [binary])
  let nativeInputs = pipeline.nativeBuildInputs(prepared: prepared, profile: profile)
  let headers = try sourceHeaders(tools: key.tools, adapter: directory + "/" + modules.pathStem(path: nativeInputs.binary) + ".extern.c")
  let headerRecords = try hashFiles(cache: cache, files: headers)
  // Do not keep the generated adapter path in the input records; it belongs
  // to the artifact section, whose directory survives this invocation.
  let staging = firstLine(text: try runTool(program: "mktemp", arguments: ["-d", cache.root + "/work/run.XXXXXX"], input: RunClosedInput, operation: "stage source cache artifacts"))
  let bundle = cache.root + "/entries/" + key.digest + ".graph." + string.slice(of: staging, from: match string.length(of: staging) - 6 { Ok(value) => value, Err(_) => string.length(of: staging) }, to: string.length(of: staging))
  try runEffect(program: "cp", arguments: ["-Rl", "--", directory + "/.", staging], input: RunClosedInput, operation: "copy source cache artifacts")
  let artifactRecords = replaceAll(text: try hashFiles(cache: cache, files: try treeFiles(directory: staging)), find: staging + "/", with: bundle + "/")
  try runEffect(program: "mv", arguments: ["--", staging, bundle], input: RunClosedInput, operation: "publish source cache artifacts")
  let body = bundle + "\n" + binary + "\n" + sourceRecords + binaryRecords + headerRecords + "--artifacts--\n" + artifactRecords
  let contents = "uno-source-cache-v1 " + (try hashText(cache: cache, contents: body)) + "\n" + body
  let staged = firstLine(text: try runTool(program: "mktemp", arguments: [cache.root + "/work/run.XXXXXX"], input: RunClosedInput, operation: "stage source cache manifest"))
  try match hostFs.writeText(file: staged, contents: contents) {
    Err(error) => Err(CacheError(message: "write source cache manifest: " + error.message)),
    Ok(_) => Ok(void),
  }
  try runEffect(program: "mv", arguments: ["-f", "--", staged, cache.root + "/entries/" + key.digest + ".manifest"], input: RunClosedInput, operation: "publish source cache manifest")
  return evict(cache: cache)
}

function snapshotsMatchDisk(snapshots: List<SourceOverlay>): Pred {
  return match snapshots {
    [] => Yes,
    [snapshot, ...rest] => match hostFs.readText(file: snapshot.path, maximumBytes: 67108864) {
      Err(_) => No,
      Ok(current) => if (current == snapshot.source) {
        produce snapshotsMatchDisk(snapshots: rest)
      } else {
        produce No
      },
    },
  }
}

function sourceHeaders(tools: NativeCacheTools, adapter: String): Result<List<String>, CacheError> {
  let rule = try runTool(program: tools.clang, arguments: ["-M", "-MT", "uno-native-dependencies", "-DUNO_OFFSET_LIST_VIEWS=1", "-target", tools.triple, "-I", ".", adapter], input: RunClosedInput, operation: "inspect source cache headers")
  return Ok(list.filter(over: try dependencyPaths(rule: rule), where: (file: String) => if (file == adapter) { produce Drop } else { produce Keep }))
}

function hashText(cache: RunCache, contents: String): Result<String, CacheError> {
  return hexDigest(line: try runTool(program: cache.hasher.program, arguments: cache.hasher.prefix, input: RunInput(bytes: bytes.fromUtf8(of: contents)), operation: "hash source cache material"))
}

function treeFiles(directory: String): Result<List<String>, CacheError> {
  let listing = try runTool(program: "find", arguments: ["-L", directory, "-type", "f"], input: RunClosedInput, operation: "enumerate cache identity tree " + directory)
  let sorted = try runTool(program: "sort", arguments: [], input: RunInput(bytes: bytes.fromUtf8(of: listing)), operation: "sort cache identity files")
  return Ok(list.filter(over: splitOn(text: sorted, separator: "\n"), where: (file: String) => if (file == "") { produce Drop } else { produce Keep }))
}

function hashFiles(cache: RunCache, files: List<String>): Result<String, CacheError> {
  if (files == []) { return Ok("") }
  try requireDigestPaths(files: files)
  return runTool(program: cache.hasher.program, arguments: appendAll(values: cache.hasher.prefix, onto: list.prepend(item: "--", onto: files)), input: RunClosedInput, operation: "hash source cache files")
}

function requireDigestPath(file: String): Result<void, CacheError> {
  if (util.contains(s: file, needle: "\n") == Yes || util.contains(s: file, needle: "\u{D}") == Yes || util.contains(s: file, needle: "\\") == Yes) {
    return Err(CacheError(message: "source cache paths cannot contain newline, carriage return or backslash: " + inspect(file)))
  }
  return Ok(void)
}

function requireDigestPaths(files: List<String>): Result<void, CacheError> {
  return match files { [] => Ok(void), [file, ...rest] => { try requireDigestPath(file: file) produce requireDigestPaths(files: rest) } }
}

function digestPaths(records: String): Result<List<String>, CacheError> {
  return digestLines(lines: splitOn(text: records, separator: "\n"))
}

function digestLines(lines: List<String>): Result<List<String>, CacheError> {
  return match lines {
    [""] => Ok([]),
    [line, ...rest] => {
      if (string.length(of: line) < 67 || string.slice(of: line, from: 64, to: 66) != " *") {
        produce Err(CacheError(message: "invalid source cache digest record"))
      } else {
        try requireHexDigest(line: line)
        let file = string.slice(of: line, from: 66, to: string.length(of: line))
        try requireDigestPath(file: file)
        produce Ok(list.prepend(item: file, onto: try digestLines(lines: rest)))
      }
    },
    [] => Err(CacheError(message: "unterminated source cache digest records")),
  }
}

function requireArtifactPaths(files: List<String>, bundle: String): Result<void, CacheError> {
  return match files {
    [] => Ok(void),
    [file, ...rest] => if (util.startsWith(s: file, prefix: bundle + "/") == No || util.contains(s: file, needle: "/../") == Yes) {
      produce Err(CacheError(message: "artifact outside source cache generation: " + file))
    } else { produce requireArtifactPaths(files: rest, bundle: bundle) },
  }
}

/// Copy verified native artifacts to the explicitly requested output directory.
export function copyArtifacts(directory: String, outDir: String): Result<void, CacheError> {
  try runEffect(program: "mkdir", arguments: ["-p", "--", outDir], input: RunClosedInput, operation: "create native output directory")
  try runEffect(program: "cp", arguments: ["-R", "--", directory + "/.", outDir], input: RunClosedInput, operation: "copy native output artifacts")
  return Ok(void)
}

export function copyBinary(binary: String, destination: String): Result<void, CacheError> {
  try runEffect(program: "cp", arguments: ["--", binary, destination], input: RunClosedInput, operation: "restore linked binary")
  return Ok(void)
}
