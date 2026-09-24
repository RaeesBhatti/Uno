#!/usr/bin/env -S ./bin/uno run
// Install selfhosted uno into a prefix (default ~/.local).
//
//   ./tools/install.uno
//   ./tools/install.uno /usr/local
//   UNO_BIN=./bin/uno ./tools/install.uno ~/.local

import "uno:list"
import "uno:string"
import "posix:io"
import "posix:env"
import "file:./lib.uno" as lib
import { type Pred, Yes, No } from "file:./lib.uno"

export function main(): Int {
  let args = lib.scriptArgs(unused: 0)
  let from = lib.resolveUno(arg: None)
  let prefix = match list.head(of: args) {
    None => defaultPrefix(unused: 0),
    Some(p) => p,
  }
  return install(from: from, prefix: prefix)
}

export function install(from: String, prefix: String): Int {
  if (lib.ensureUno(bin: from) != 0) {
    return 2
  } else {
    let destDir = prefix + "/bin"
    let dest = destDir + "/uno"
    let destReady = lib.mkdirp(path: destDir)
    let workspaceReady = lib.mkdirp(path: "bin")
    if (destReady != 0 || workspaceReady != 0) {
      io.eprint(message: "error: cannot prepare Uno install directories")
      return 2
    } else {
      let workspace = if (from == "./bin/uno" || from == "bin/uno") {
        produce 0
      } else {
        let copied = lib.cp(from: from, to: "bin/uno")
        let executable = lib.chmodX(path: "bin/uno")
        produce if (copied == 0 && executable == 0) { produce 0 } else { produce 2 }
      }
      if (workspace != 0) {
        io.eprint(message: "error: failed to promote workspace bin/uno")
        return workspace
      } else {
        let sameAsWorkspace = (from == "./bin/uno" || from == "bin/uno")
          && (dest == "./bin/uno" || dest == "bin/uno")
        let copied = if (sameAsWorkspace) {
          produce 0
        } else {
          produce lib.cp(from: from, to: dest)
        }
        let executable = lib.chmodX(path: dest)
        if (copied != 0 || executable != 0) {
          io.eprint(message: "error: install to " + dest + " failed")
          return 2
        } else if (lib.runExitBounded(cmd: dest, args: ["version"], seconds: 10) != 0) {
          io.eprint(message: "error: installed Uno failed its version smoke test: " + dest)
          return 1
        } else {
          io.print(message: "installed: " + dest)
          io.print(message: "workspace: bin/uno")
          io.print(message: "add to PATH: export PATH=\"" + destDir + ":$PATH\"")
          return 0
        }
      }
    }
  }
}

export function defaultPrefix(unused: Int): String {
  if (unused != 0) {
    io.eprint(message: "defaultPrefix expects the explicit unit sentinel 0")
    return "/usr/local"
  } else {
    return match env.get(name: "HOME") {
      None => "/usr/local",
      Some(h) => string.concat(left: h, right: "/.local"),
    }
  }
}
