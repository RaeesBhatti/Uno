#!/usr/bin/env -S ./bin/uno run
// Build and install the compiler plus all local editor artifacts.
//
//   ./tools/build-all.uno
//   ./tools/build-all.uno --skip-grammar
//   ./tools/build-all.uno --skip-extension
//   ./tools/build-all.uno --skip-install
//   ./tools/build-all.uno --prefix /usr/local
//
// Compiler builds run with an explicit 384 MiB heap ceiling and 64 MiB
// stack. Every compiler and external build command has a wall-clock bound.

import "uno:list"
import "uno:string"
import "posix:io"
import "posix:env"
import "file:../src/host_fs.uno" as hostFs
import "file:./lib.uno" as lib
import { type Pred, Yes, No } from "file:./lib.uno"
import "file:./install.uno" as install

type BuildOptions = BuildOptions(
  skipGrammar: Pred,
  skipExtension: Pred,
  skipInstall: Pred,
  prefix: String,
)

type ParsedOptions =
  | Build(options: BuildOptions)
  | ShowHelp
  | InvalidOptions(message: String)

type RewriteScan = RewriteScan(
  text: String,
  inGrammar: Pred,
  sectionSeen: Pred,
  repositorySeen: Pred,
  revisionSeen: Pred,
)

type RewriteResult =
  | Rewritten(text: String)
  | RewriteFailed(message: String)

export function main(): Int {
  let defaults = BuildOptions(
    skipGrammar: No,
    skipExtension: envFlag(name: "UNO_SKIP_EDITOR"),
    skipInstall: envFlag(name: "UNO_SKIP_INSTALL"),
    prefix: install.defaultPrefix(unused: 0),
  )
  return match parseOptions(args: lib.scriptArgs(unused: 0), options: defaults) {
    ShowHelp => {
      printHelp(unused: 0)
      produce 0
    },
    InvalidOptions(message: message) => {
      io.eprint(message: "error: " + message)
      io.eprint(message: "try: ./tools/build-all.uno --help")
      produce 2
    },
    Build(options: options) => buildAll(options: options),
  }
}

function parseOptions(args: List<String>, options: BuildOptions): ParsedOptions {
  return match args {
    [] => Build(options: options),
    ["-h", ..._] => ShowHelp,
    ["--help", ..._] => ShowHelp,
    ["--skip-grammar", ...rest] => parseOptions(
      args: rest,
      options: BuildOptions(
        skipGrammar: Yes,
        skipExtension: options.skipExtension,
        skipInstall: options.skipInstall,
        prefix: options.prefix,
      ),
    ),
    ["--skip-extension", ...rest] => parseOptions(
      args: rest,
      options: BuildOptions(
        skipGrammar: options.skipGrammar,
        skipExtension: Yes,
        skipInstall: options.skipInstall,
        prefix: options.prefix,
      ),
    ),
    ["--skip-install", ...rest] => parseOptions(
      args: rest,
      options: BuildOptions(
        skipGrammar: options.skipGrammar,
        skipExtension: options.skipExtension,
        skipInstall: Yes,
        prefix: options.prefix,
      ),
    ),
    ["--prefix"] => InvalidOptions(message: "--prefix requires a path"),
    ["--prefix", prefix, ...rest] => if (string.length(of: prefix) == 0) {
      produce InvalidOptions(message: "--prefix requires a non-empty path")
    } else {
      produce parseOptions(
        args: rest,
        options: BuildOptions(
          skipGrammar: options.skipGrammar,
          skipExtension: options.skipExtension,
          skipInstall: options.skipInstall,
          prefix: prefix,
        ),
      )
    },
    [unknown, ..._] => InvalidOptions(message: "unknown flag `" + unknown + "`"),
  }
}

function envFlag(name: String): Pred {
  return match env.get(name: name) {
    Some("1") => Yes,
    _ => No,
  }
}

function printHelp(unused: Int): void {
  if (unused != 0) {
    io.eprint(message: "printHelp expects the explicit unit sentinel 0")
  }
  io.print(message: "Build compiler, install Uno, and build Tree-sitter + Zed artifacts.")
  io.print(message: "")
  io.print(message: "usage: ./tools/build-all.uno [options]")
  io.print(message: "")
  io.print(message: "  --skip-grammar    skip grammar generate/test/WASM/pin")
  io.print(message: "  --skip-extension  build compiler only (UNO_SKIP_EDITOR=1)")
  io.print(message: "  --skip-install    do not install Uno (UNO_SKIP_INSTALL=1)")
  io.print(message: "  --prefix PATH     install under PATH/bin (default ~/.local)")
  io.print(message: "  -h, --help        show this help")
  return void
}

function buildAll(options: BuildOptions): Int {
  let root = lib.runStdoutBounded(cmd: "pwd", args: [], seconds: 10)
  let seed = lib.resolveUno(arg: None)
  if (string.length(of: root) == 0) {
    io.eprint(message: "error: cannot determine repository root")
    return 2
  } else if (lib.fileExists(path: "src/main.uno") == No
    || lib.fileExists(path: "zed-extension/extension.toml") == No) {
    io.eprint(message: "error: run tools/build-all.uno from the Uno repository root")
    return 2
  } else if (lib.ensureUno(bin: seed) != 0) {
    return 2
  } else {
    io.print(message: "==> fixed-point compiler bootstrap")
    let boot = runStep(
      label: "compiler bootstrap",
      cmd: "/usr/bin/env",
      args: [
        "UNO_MAX_HEAP_BYTES=402653184",
        "UNO_STACK_SIZE=67108864",
        seed,
        "run",
        "tools/bootstrap.uno",
        seed,
      ],
      seconds: 900,
    )
    if (boot != 0) {
      return boot
    } else {
      let installed = if (options.skipInstall == Yes) {
        io.print(message: "==> skip install (--skip-install / UNO_SKIP_INSTALL=1)")
        produce 0
      } else {
        io.print(message: "==> install bin/uno → " + options.prefix + "/bin/uno")
        produce install.install(from: "./bin/uno", prefix: options.prefix)
      }
      if (installed != 0) {
        return installed
      } else if (options.skipExtension == Yes) {
        io.print(message: "==> skip editor pieces (--skip-extension / UNO_SKIP_EDITOR=1)")
        io.print(message: "==> build-all complete")
        io.print(message: "    compiler: " + root + "/bin/uno")
        return 0
      } else {
        return buildEditor(root: root, options: options)
      }
    }
  }
}

function buildEditor(root: String, options: BuildOptions): Int {
  io.print(message: "==> sync Tree-sitter queries → Zed")
  let synced = syncQueries(names: [
    "highlights", "brackets", "indents", "locals",
    "outline", "textobjects", "injections",
  ])
  if (synced != 0) {
    return synced
  } else {
    let grammar = if (options.skipGrammar == Yes) {
      io.print(message: "==> skip grammar (--skip-grammar)")
      produce 0
    } else {
      produce buildGrammar(root: root)
    }
    if (grammar != 0) {
      return grammar
    } else {
      return buildZedExtension(root: root, grammarBuilt: options.skipGrammar == No ? Yes : No)
    }
  }
}

function syncQueries(names: List<String>): Int {
  return match names {
    [] => 0,
    [name, ...rest] => {
      let source = "tree-sitter-uno/queries/" + name + ".scm"
      let target = "zed-extension/languages/uno/" + name + ".scm"
      if (lib.fileExists(path: source) == No) {
        io.eprint(message: "error: required query missing: " + source)
        produce 2
      } else if (lib.cp(from: source, to: target) != 0) {
        io.eprint(message: "error: query copy failed: " + source + " → " + target)
        produce 2
      } else {
        produce syncQueries(names: rest)
      }
    },
  }
}

function buildGrammar(root: String): Int {
  if (lib.fileExists(path: "tree-sitter-uno/package.json") == No) {
    io.eprint(message: "error: tree-sitter-uno/package.json is missing")
    return 2
  } else {
    let dependencies = if (lib.fileExists(
      path: "tree-sitter-uno/node_modules/.bin/tree-sitter",
    ) == Yes) {
      produce 0
    } else {
      produce runStep(
        label: "install Tree-sitter dependencies",
        cmd: "npm",
        args: ["--prefix", "tree-sitter-uno", "ci", "--silent"],
        seconds: 300,
      )
    }
    if (dependencies != 0) {
      return dependencies
    } else if (runStep(
      label: "Tree-sitter generate",
      cmd: "npm",
      args: ["--prefix", "tree-sitter-uno", "run", "generate"],
      seconds: 120,
    ) != 0) {
      return 1
    } else if (runStep(
      label: "Tree-sitter corpus",
      cmd: "npm",
      args: ["--prefix", "tree-sitter-uno", "test"],
      seconds: 120,
    ) != 0) {
      return 1
    } else {
      let cleared = lib.runExit(cmd: "rm", args: [
        "-f",
        "tree-sitter-uno/tree-sitter-uno.wasm",
        "zed-extension/grammars/uno.wasm",
      ])
      if (cleared != 0) {
        io.eprint(message: "error: cannot clear stale grammar WASM artifacts")
        return 2
      } else if (runStep(
        label: "Tree-sitter parser WASM",
        cmd: "npm",
        args: ["--prefix", "tree-sitter-uno", "run", "build-wasm"],
        seconds: 300,
      ) != 0) {
        io.eprint(
          message: "error: grammar WASM needs Emscripten or a running Docker-compatible daemon",
        )
        return 1
      } else if (lib.fileExists(path: "tree-sitter-uno/tree-sitter-uno.wasm") == No) {
        io.eprint(message: "error: Tree-sitter build did not produce tree-sitter-uno.wasm")
        return 1
      } else {
        let prepared = lib.mkdirp(path: "zed-extension/grammars")
        if (prepared != 0) {
          io.eprint(message: "error: cannot prepare zed-extension/grammars")
          return 2
        } else if (lib.cp(
          from: "tree-sitter-uno/tree-sitter-uno.wasm",
          to: "zed-extension/grammars/uno.wasm",
        ) != 0) {
          io.eprint(message: "error: failed to install grammar WASM")
          return 2
        } else {
          return pinGrammar(root: root)
        }
      }
    }
  }
}

function pinGrammar(root: String): Int {
  let pin = "zed-extension/grammars/uno-src"
  io.print(message: "==> snapshot current grammar → " + pin)
  let removed = lib.rmrf(path: pin)
  let made = lib.mkdirp(path: pin)
  if (removed != 0 || made != 0) {
    io.eprint(message: "error: cannot prepare grammar pin repository")
    return 2
  } else if (runStep(
    label: "snapshot grammar sources",
    cmd: "/usr/bin/rsync",
    args: [
      "-a", "--delete",
      "--exclude", ".git",
      "--exclude", "node_modules",
      "--exclude", "build",
      "--exclude", "*.wasm",
      "tree-sitter-uno/",
      pin + "/",
    ],
    seconds: 60,
  ) != 0) {
    return 1
  } else if (runStep(
    label: "initialize grammar pin",
    cmd: "git",
    args: ["-C", pin, "init", "-q"],
    seconds: 30,
  ) != 0) {
    return 1
  } else if (runStep(
    label: "stage grammar pin",
    cmd: "git",
    args: ["-C", pin, "add", "-A"],
    seconds: 30,
  ) != 0) {
    return 1
  } else if (runStep(
    label: "commit grammar pin",
    cmd: "git",
    args: [
      "-C", pin,
      "-c", "user.email=uno-build@localhost",
      "-c", "user.name=Uno Build",
      "-c", "commit.gpgsign=false",
      "commit", "-q", "--allow-empty", "-m", "Uno grammar pin for Zed dev extension",
    ],
    seconds: 30,
  ) != 0) {
    return 1
  } else {
    let revision = lib.runStdoutBounded(
      cmd: "git",
      args: ["-C", pin, "rev-parse", "HEAD"],
      seconds: 30,
    )
    if (string.length(of: revision) == 0) {
      io.eprint(message: "error: cannot resolve grammar pin revision")
      return 1
    } else {
      return rewriteGrammarPin(
        path: "zed-extension/extension.toml",
        repository: "file://" + root + "/" + pin,
        revision: revision,
      )
    }
  }
}

function rewriteGrammarPin(
  path: String,
  repository: String,
  revision: String,
): Int {
  if (lib.contains(s: repository, needle: "\"") == Yes) {
    io.eprint(message: "error: repository path contains an unsupported quote")
    return 2
  } else {
    return match hostFs.readText(file: path, maximumBytes: 16777216) {
      Err(e) => {
        io.eprint(message: "error: read " + path + ": " + e.message)
        produce 2
      },
      Ok(source) => match rewriteGrammarLines(
        lines: lib.lines(s: source),
        repository: repository,
        revision: revision,
        scan: RewriteScan(
          text: "",
          inGrammar: No,
          sectionSeen: No,
          repositorySeen: No,
          revisionSeen: No,
        ),
      ) {
        RewriteFailed(message: message) => {
          io.eprint(message: "error: " + message)
          produce 2
        },
        Rewritten(text: text) => match hostFs.writeText(file: path, contents: text) {
          Err(e) => {
            io.eprint(message: "error: write " + path + ": " + e.message)
            produce 2
          },
          Ok(_) => {
            io.print(message: "    grammar rev=" + revision)
            produce 0
          },
        },
      },
    }
  }
}

function rewriteGrammarLines(
  lines: List<String>,
  repository: String,
  revision: String,
  scan: RewriteScan,
): RewriteResult {
  return match lines {
    [] => if (scan.sectionSeen == Yes
      && scan.repositorySeen == Yes
      && scan.revisionSeen == Yes) {
      produce Rewritten(text: scan.text)
    } else {
      produce RewriteFailed(message: "incomplete [grammars.uno] section in extension.toml")
    },
    [line, ...rest] => {
      let trimmed = lib.trim(s: line)
      let startsSection = lib.startsWith(s: trimmed, prefix: "[")
      let isGrammar = trimmed == "[grammars.uno]"
      let leavingGrammar = scan.inGrammar == Yes && startsSection == Yes && !(isGrammar)
      let inside = if (isGrammar) {
        produce Yes
      } else if (leavingGrammar) {
        produce No
      } else {
        produce scan.inGrammar
      }
      let repoLine = inside == Yes
        && lib.startsWith(s: trimmed, prefix: "repository = ") == Yes
      let revLine = inside == Yes
        && lib.startsWith(s: trimmed, prefix: "rev = ") == Yes
      let rendered = if (repoLine) {
        produce "repository = \"" + repository + "\""
      } else if (revLine) {
        produce "rev = \"" + revision + "\""
      } else {
        produce line
      }
      produce rewriteGrammarLines(
        lines: rest,
        repository: repository,
        revision: revision,
        scan: RewriteScan(
          text: scan.text + rendered + "\n",
          inGrammar: inside,
          sectionSeen: if (isGrammar) { produce Yes } else { produce scan.sectionSeen },
          repositorySeen: if (repoLine) { produce Yes } else { produce scan.repositorySeen },
          revisionSeen: if (revLine) { produce Yes } else { produce scan.revisionSeen },
        ),
      )
    },
  }
}

function buildZedExtension(root: String, grammarBuilt: Pred): Int {
  let cleared = lib.runExit(cmd: "rm", args: ["-f", "zed-extension/extension.wasm"])
  if (cleared != 0) {
    io.eprint(message: "error: cannot clear stale Zed extension WASM")
    return 2
  } else if (runStep(
    label: "install wasm32-wasip2 target",
    cmd: "rustup",
    args: ["target", "add", "wasm32-wasip2"],
    seconds: 300,
  ) != 0) {
    return 1
  } else if (runStep(
    label: "build Zed extension WASM",
    cmd: "cargo",
    args: [
      "build", "--release", "--target", "wasm32-wasip2",
      "--manifest-path", "zed-extension/Cargo.toml",
    ],
    seconds: 600,
  ) != 0) {
    return 1
  } else {
    let local = "zed-extension/target/wasm32-wasip2/release/zed_uno.wasm"
    let workspace = "target/wasm32-wasip2/release/zed_uno.wasm"
    let source = if (lib.fileExists(path: local) == Yes) {
      produce local
    } else {
      produce workspace
    }
    if (lib.fileExists(path: source) == No) {
      io.eprint(message: "error: cargo did not produce zed_uno.wasm")
      return 1
    } else if (lib.cp(from: source, to: "zed-extension/extension.wasm") != 0) {
      io.eprint(message: "error: failed to install zed-extension/extension.wasm")
      return 2
    } else {
      io.print(message: "==> build-all complete")
      io.print(message: "    compiler:  " + root + "/bin/uno")
      if (grammarBuilt == Yes) {
        io.print(message: "    grammar:   " + root + "/zed-extension/grammars/uno.wasm")
      } else {
        io.print(message: "    grammar:   skipped")
      }
      io.print(message: "    extension: " + root + "/zed-extension/extension.wasm")
      io.print(message: "    reinstall the Uno dev extension and restart its language server")
      return 0
    }
  }
}

function runStep(
  label: String,
  cmd: String,
  args: List<String>,
  seconds: Int,
): Int {
  io.print(message: "==> " + label)
  let code = lib.runInheritBounded(cmd: cmd, args: args, seconds: seconds)
  if (code != 0) {
    io.eprint(message: "error: " + label + " failed (exit=" + lib.intStr(n: code) + ")")
  }
  return code
}
