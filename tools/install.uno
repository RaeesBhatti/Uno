#!/usr/bin/env -S ./bin/uno run
// Install from the repository root. UNO_BIN selects the compiler to package.
// A complete generation is validated before the public bin/uno link changes.

import "uno:list"
import "uno:string"
import "posix:io"
import "posix:env"
import "posix:path" as path
import { Capture, InheritEnvironment, InheritWorkingDirectory, RunClosedInput } from "posix:process"
import "file:../src/host_fs.uno" as hostFs
import "file:../src/version.uno" as version
import "file:./lib.uno" as lib

extern "<stdio.h>" for posix {
  function "rename" as renamePath(from: *String, to: *String): Int
}

extern "<errno.h>" for posix {
  variable "errno" as hostErrno: Int
}

type InstallFailure = PreparationFailure | ValidationFailure
type InstallError = InstallError(message: String, failure: InstallFailure)
type Installed = Installed(prefix: String, bundle: String)

export function main(): Int {
  return match lib.scriptArgs(unused: 0) {
    [] => install(from: lib.resolveUno(arg: None), prefix: defaultPrefix()),
    [prefix] => install(from: lib.resolveUno(arg: None), prefix: prefix),
    _ => {
      io.eprint(message: "usage: tools/install.uno [prefix]")
      produce 2
    },
  }
}

export function install(from: String, prefix: String): Int {
  return match installDistribution(from: from, prefix: prefix) {
    Err(error) => {
      io.eprint(message: error.message)
      produce match error.failure {
        PreparationFailure => 2,
        ValidationFailure => 1,
      }
    },
    Ok(installed) => {
      io.print(message: "installed: " + installed.prefix + "/bin/uno")
      io.print(message: "distribution: " + installed.bundle)
      io.print(message: "add to PATH: export PATH=\"" + installed.prefix + "/bin:$PATH\"")
      produce 0
    },
  }
}

function installDistribution(from: String, prefix: String): Result<Installed, InstallError> {
  if (prefix == "") {
    return Err(InstallError(message: "HOME is unset or empty; supply an install prefix", failure: PreparationFailure))
  }
  let compiler = try canonicalPath(value: from, subject: "compiler")
  let actual = try command(cmd: compiler, args: ["version"])
  if (actual != "uno " + version.release + " (selfhost llvm)") {
    return Err(InstallError(
      message: "compiler release does not match source distribution " + version.release + ": " + actual,
      failure: PreparationFailure,
    ))
  }
  try match path.fromString(value: prefix) {
    Err(error) => Err(InstallError(message: "invalid install prefix: " + error.message, failure: PreparationFailure)),
    Ok(_) => Ok(void),
  }
  if (lib.mkdirp(path: prefix + "/bin") != 0 || lib.mkdirp(path: prefix + "/lib/uno") != 0) {
    return Err(InstallError(message: "cannot prepare install prefix " + prefix, failure: PreparationFailure))
  }
  let absolutePrefix = try canonicalPath(value: prefix, subject: "install prefix")
  let bundle = try command(cmd: "mktemp", args: ["-d", absolutePrefix + "/lib/uno/" + version.release + ".XXXXXX"])
  if (lib.mkdirp(path: bundle + "/bin") != 0 || lib.cp(from: compiler, to: bundle + "/bin/uno") != 0
    || lib.chmodX(path: bundle + "/bin/uno") != 0) {
    return Err(InstallError(message: "cannot prepare compiler bundle; retained " + bundle, failure: PreparationFailure))
  }
  try match command(cmd: "cp", args: ["-R", "lib", "packages", bundle]) {
    Err(error) => Err(InstallError(message: error.message + "; retained " + bundle, failure: error.failure)),
    Ok(_) => Ok(void),
  }
  // `packages/dev` is Node tooling with its own installed dependencies, not an
  // importable package.
  if (lib.rmrf(path: bundle + "/packages/dev") != 0) {
    return Err(InstallError(message: "cannot prepare package bundle; retained " + bundle, failure: PreparationFailure))
  }
  try match hostFs.writeText(file: bundle + "/lib/.uno-distribution-version", contents: version.release + "\n") {
    Err(error) => Err(InstallError(message: "cannot stamp bundle " + bundle + ": " + error.message, failure: PreparationFailure)),
    Ok(_) => Ok(void),
  }
  let scratch = try match command(cmd: "mktemp", args: ["-d", "-t", "uno-install.XXXXXX"]) {
    Err(error) => Err(InstallError(message: error.message + "; retained " + bundle, failure: error.failure)),
    Ok(value) => Ok(value),
  }
  let probe = "import \"uno:string\"\nimport \"pkg:formats/xml\" as xml\nexport function main(): Int {\n"
    + "  let installed = string.concat(left: \"installed \", right: \"<uno>\")\n"
    + "  return if (xml.escapeXml(text: installed) == \"installed &lt;uno&gt;\") { produce 0 } else { produce 1 }\n}\n"
  try match hostFs.writeText(file: scratch + "/main.uno", contents: probe) {
    Err(error) => Err(InstallError(
      message: "cannot write install probe: " + error.message + "; retained bundle " + bundle + " and external project " + scratch,
      failure: PreparationFailure,
    )),
    Ok(_) => Ok(void),
  }
  // The fixed shell script only supplies cwd and removes the development
  // override. Paths are separate argv elements; none is shell source.
  try match command(cmd: "/bin/sh", args: [
    "-c",
    "cd \"$1\" || exit; unset UNO_LIB; \"$2\" check main.uno && \"$2\" build main.uno --target posix --out native && ./native/main && \"$2\" build main.uno --target web --out web && node --input-type=module -e 'const m = await import(\"./web/main.mjs\"); process.exit(await m.main());'",
    "uno-install-validation",
    scratch,
    bundle + "/bin/uno",
  ]) {
    Err(error) => Err(InstallError(
      message: "distribution validation failed: " + error.message + "\nretained bundle " + bundle + " and external project " + scratch,
      failure: ValidationFailure,
    )),
    Ok(_) => Ok(void),
  }
  if (lib.rmrf(path: scratch) != 0) {
    return Err(InstallError(message: "cannot remove successful validation project " + scratch + "; retained " + bundle, failure: PreparationFailure))
  }
  // Publish only the complete generation. Existing processes retain the old
  // executable and tree while this same-directory rename switches the link.
  let name = string.slice(of: bundle, from: string.length(of: absolutePrefix + "/lib/uno/"), to: string.length(of: bundle))
  let link = absolutePrefix + "/bin/.uno-" + name
  try match command(cmd: "ln", args: ["-s", "../lib/uno/" + name + "/bin/uno", link]) {
    Err(error) => Err(InstallError(message: error.message + "; retained " + bundle, failure: error.failure)),
    Ok(_) => Ok(void),
  }
  let destination = absolutePrefix + "/bin/uno"
  if (renamePath(from: *link, to: *destination) != 0) {
    let code = hostErrno
    return Err(InstallError(
      message: "cannot publish " + destination + "; rename errno=" + lib.intStr(n: code) + "; retained " + bundle + " and " + link,
      failure: PreparationFailure,
    ))
  }
  return Ok(Installed(prefix: absolutePrefix, bundle: bundle))
}

function canonicalPath(value: String, subject: String): Result<String, InstallError> {
  let validated = try match path.fromString(value: value) {
    Err(error) => Err(InstallError(message: "invalid " + subject + " path: " + error.message, failure: PreparationFailure)),
    Ok(validatedPath) => Ok(validatedPath),
  }
  return match path.canonicalize(path: validated) {
    Err(error) => Err(InstallError(message: "cannot resolve " + subject + ": " + error.message, failure: PreparationFailure)),
    Ok(resolvedPath) => Ok(path.display(path: resolvedPath)),
  }
}

function command(cmd: String, args: List<String>): Result<String, InstallError> {
  return match lib.runCaptureBounded(cmd: cmd, args: args, seconds: 180,
    environment: InheritEnvironment, workingDirectory: InheritWorkingDirectory,
    input: RunClosedInput, stdoutBytes: 4194304, stderrBytes: 4194304,
  ) {
    Err(error) => Err(InstallError(message: "cannot run " + cmd + ": " + error.message, failure: PreparationFailure)),
    Ok(Capture(status, outputBytes, errorBytes)) => {
      let code = lib.exitCode(status: status)
      let stdout = lib.outputText(contents: outputBytes, operation: "process stdout")
      let stderr = lib.outputText(contents: errorBytes, operation: "process stderr")
      produce if (code == 0) {
        produce Ok(lib.trim(s: stdout))
      } else {
        produce Err(InstallError(message: cmd + " exited " + lib.intStr(n: code) + ": " + stdout + stderr, failure: PreparationFailure))
      }
    },
  }
}

/// The per-user prefix, or "" without a home directory; `install` rejects "".
export function defaultPrefix(): String {
  return match env.get(name: "HOME") {
    Ok(Some("")) | Ok(None) => "",
    Ok(Some(home)) => home + "/.local",
    Err(error) => {
      io.eprint(message: "error: " + error.message)
      produce ""
    },
  }
}
