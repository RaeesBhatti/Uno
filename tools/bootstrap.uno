#!/usr/bin/env -S ./bin/uno run
// Seed-only adaptive fixed-point bootstrap (shebang script).
//
//   ./tools/bootstrap.uno
//   ./tools/bootstrap.uno ./bin/uno
//
// Builds two isolated durable stages. If they differ, builds one more and
// requires stage2≡stage3. Runs gates and atomically promotes bin/uno. Source,
// library and stages remain under ignored dist/ for evidence and recovery.

import "uno:list"
import "uno:string"
import "posix:io"
import "posix:path" as hostPath
import "file:./lib.uno" as lib
import { type Pred, Yes, No } from "file:./lib.uno"
import "file:./gates.uno" as gates

export function main(): Int {
  let args = lib.scriptArgs(unused: 0)
  let seed = lib.resolveUnoFromArgs(args: args)
  return bootstrapFromSeed(seed: seed)
}

export function bootstrapFromSeed(seed: String): Int {
  io.print(message: "==> adaptive selfhost bootstrap (no cargo/host uno)")
  io.print(message: "    seed=" + seed)
  if (lib.ensureUno(bin: seed) != 0) {
    return 2
  } else {
    if (lib.mkdirp(path: "dist") != 0) {
      io.eprint(message: "error: cannot create durable bootstrap parent dist")
      return 2
    }
    return match hostPath.currentDirectory(unused: 0) {
      Err(error) => { io.eprint(message: "error: cannot locate bootstrap checkout: " + error.message) produce 2 },
      Ok(value) => bootstrapInDirectory(seed: seed, directory: hostPath.display(path: value)),
    }
  }
}

function bootstrapInDirectory(seed: String, directory: String): Int {
  let root = lib.runStdoutBounded(
    cmd: "mktemp", args: ["-d", directory + "/dist/uno-bootstrap.XXXXXX"], seconds: 10,
  )
  if (string.length(of: root) == 0) {
    io.eprint(message: "error: cannot create durable bootstrap directory")
    return 2
  } else {
    // Every generation compiles the same source spelling and library tree.
    // A stage executable at root/stageN/main resolves root/lib and
    // root/packages, and the sibling root/src/version.uno identifies this as a
    // source distribution.
    let snapshot = lib.runExitBounded(
      cmd: "cp",
      args: ["-R", "src", "lib", "packages", root],
      seconds: 30,
    )
    if (snapshot != 0) {
      return bootstrapFailed(root: root, message: "source/library snapshot failed", code: snapshot)
    }
    let entry = root + "/src/main.uno"
    let stage1 = root + "/stage1"
    let stage2 = root + "/stage2"
    let stage3 = root + "/stage3"
    let c1 = buildStage(compiler: seed, entry: entry, output: stage1, label: "seed → stage1")
    if (c1 != 0) {
      return bootstrapFailed(root: root, message: "stage1 build failed", code: c1)
    } else {
      let c2 = buildStage(
        compiler: stage1 + "/main",
        entry: entry,
        output: stage2,
        label: "stage1 → stage2",
      )
      if (c2 != 0) {
        return bootstrapFailed(root: root, message: "stage2 build failed", code: c2)
      } else if (stagesEqual(left: stage1, right: stage2) == Yes) {
        io.print(message: "    fixed-point stage1≡stage2 (IR + binary)")
        return finishBootstrap(root: root, directory: directory, compiler: stage2 + "/main")
      } else {
        io.print(message: "    stage1 differs from stage2; verifying one more generation")
        let c3 = buildStage(
          compiler: stage2 + "/main",
          entry: entry,
          output: stage3,
          label: "stage2 → stage3",
        )
        if (c3 != 0) {
          return bootstrapFailed(root: root, message: "stage3 build failed", code: c3)
        } else if (stagesEqual(left: stage2, right: stage3) == No) {
          return bootstrapFailed(
            root: root,
            message: "stage2 and stage3 differ; compiler did not reach a fixed point",
            code: 1,
          )
        } else {
          io.print(message: "    fixed-point stage2≡stage3 (IR + binary)")
          return finishBootstrap(root: root, directory: directory, compiler: stage3 + "/main")
        }
      }
    }
  }
}

function buildStage(compiler: String, entry: String, output: String, label: String): Int {
  io.print(message: "==> " + label)
  let made = lib.mkdirp(path: output)
  if (made != 0) {
    io.eprint(message: "error: cannot create bootstrap stage " + output)
    return 2
  } else {
    // Keep compiler-sized builds inside the normal managed-heap ceiling.
    let code = lib.runExitBounded(
      cmd: "/usr/bin/env",
      args: [
        "-u",
        "UNO_LIB",
        "UNO_MAX_HEAP_BYTES=402653184",
        "UNO_STACK_SIZE=67108864",
        compiler,
        "build",
        entry,
        "--out",
        output,
        "--target",
        "posix",
      ],
      seconds: 300,
    )
    if (code != 0) {
      io.eprint(message: "error: " + label + " failed exit=" + lib.intStr(n: code))
    }
    return code
  }
}

function stagesEqual(left: String, right: String): Pred {
  let ir = lib.runExit(
    cmd: "cmp",
    args: ["-s", left + "/main.ll", right + "/main.ll"],
  )
  let companion = lib.runExit(
    cmd: "cmp",
    args: ["-s", left + "/main.extern.c", right + "/main.extern.c"],
  )
  let bin = lib.runExit(
    cmd: "cmp",
    args: ["-s", left + "/main", right + "/main"],
  )
  return if (ir == 0 && companion == 0 && bin == 0) { produce Yes } else { produce No }
}

/// The gates check this checkout's own library, whose private modules only its
/// own `std/` tree may import. Give the compiler that tree instead of the
/// snapshot, after confirming that the two still match.
function prepareGates(root: String, directory: String, compiler: String, gated: String): Int {
  return firstFailure(commands: [
    ["diff", "-r", "-q", root + "/src", directory + "/src"],
    ["diff", "-r", "-q", root + "/lib", directory + "/lib"],
    ["diff", "-r", "-q", root + "/packages", directory + "/packages"],
    ["mkdir", "-p", gated + "/bin"],
    ["cp", compiler, gated + "/bin/uno"],
    ["ln", "-s", directory + "/lib", gated + "/lib"],
    ["ln", "-s", directory + "/packages", gated + "/packages"],
  ])
}

function firstFailure(commands: List<List<String>>): Int {
  return match commands {
    [] => 0,
    [command, ...rest] => match command {
      [] => panic("empty bootstrap command"),
      [program, ...arguments] => {
        let code = lib.runExitBounded(cmd: program, args: arguments, seconds: 60)
        produce if (code == 0) { produce firstFailure(commands: rest) } else {
          io.eprint(message: "error: `" + string.join(items: command, separator: " ") + "` failed exit=" + lib.intStr(n: code))
          produce code
        }
      },
    },
  }
}

function finishBootstrap(root: String, directory: String, compiler: String): Int {
  io.print(message: "==> gating suites on fixed-point compiler (hard-fail)")
  let gated = root + "/gates"
  let prepared = prepareGates(root: root, directory: directory, compiler: compiler, gated: gated)
  if (prepared != 0) {
    return bootstrapFailed(root: root, message: "cannot gate the compiler against this checkout", code: prepared)
  }
  let validated = gates.validate(uno: gated + "/bin/uno")
  if (validated != 0) {
    return bootstrapFailed(
      root: root,
      message: "validation failed",
      code: validated,
    )
  } else {
    let ready = lib.mkdirp(path: "bin")
    let copied = if (ready == 0) {
      produce lib.cp(from: compiler, to: "bin/uno")
    } else {
      produce ready
    }
    let executable = if (copied == 0) {
      produce lib.chmodX(path: "bin/uno")
    } else {
      produce copied
    }
    if (ready != 0 || copied != 0 || executable != 0) {
      return bootstrapFailed(root: root, message: "promotion to bin/uno failed", code: 2)
    } else {
      io.print(message: "==> adaptive bootstrap ok")
      io.print(message: "    compiler: bin/uno")
      io.print(message: "    validated source, library and stages retained: " + root)
      return 0
    }
  }
}

function bootstrapFailed(root: String, message: String, code: Int): Int {
  io.eprint(message: "error: " + message)
  io.eprint(message: "bootstrap stages retained for diagnosis: " + root)
  return code
}
