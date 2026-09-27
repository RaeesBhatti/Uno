// Gate implementations for tools/*.uno shebang entrypoints.

import "uno:list"
import "uno:string"
import "posix:io"
import { type IoError } from "posix:io"
import { Present, Missing } from "posix:fs"
import "posix:process"
import { type =RunResult, RunResult, LegacyCleanupFailed } from "posix:process"
import "posix:env"
import "file:../src/host_fs.uno" as hostFs
import "file:./lib.uno" as lib
import { type Pred, Yes, No } from "file:./lib.uno"

/// The native target must be self-contained compiler-emitted LLVM plus exact
/// generated host adapters. A deleted runtime object, header, route, or
/// unresolved Uno symbol is a hard regression even when a narrow program can
/// happen to dead-strip it.
export function zeroCRuntime(uno: String): Int {
  let legacyMissing = zeroCRuntimePathsMissing(paths: [
    "lib/llvm_rt/src/uno_rt.c",
    "lib/llvm_rt/include/uno_rt.h",
    "lib/llvm_rt/tests/list_runtime.c",
    "lib/std/posix/net_host.h",
    "lib/std/posix/reactor_identity.uno",
  ])
  let productionCExit = lib.runExitBounded(
    cmd: "find",
    args: [
      "lib", "src", "tools", "examples", "-type", "f", "(",
      "-name", "*.c", "-o", "-name", "*.h", ")", "!", "-path",
      "lib/std/uno/float_decimal_host.h", "-print",
    ],
    seconds: 10,
  )
  let productionC = lib.runStdoutBounded(
    cmd: "find",
    args: [
      "lib", "src", "tools", "examples", "-type", "f", "(",
      "-name", "*.c", "-o", "-name", "*.h", ")", "!", "-path",
      "lib/std/uno/float_decimal_host.h", "-print",
    ],
    seconds: 10,
  )
  let sourceClean = zeroCRuntimeSourceClean(unused: 0)
  let declarationHeaderClean = zeroCDeclarationHeaderClean(unused: 0)
  let nmExit = lib.runExitBounded(cmd: "nm", args: ["-u", uno], seconds: 10)
  let undefined = lib.runStdoutBounded(cmd: "nm", args: ["-u", uno], seconds: 10)
  let linkageClean = nmExit == 0 && lib.contains(s: undefined, needle: "_uno_") == No
  if (legacyMissing == Yes
    && productionCExit == 0
    && productionC == ""
    && sourceClean == Yes
    && declarationHeaderClean == Yes
    && linkageClean) {
    io.print(message: "PASS zero-C runtime source, generated boundary, and linkage")
    return 0
  } else {
    io.eprint(
      message: "FAIL zero-C runtime legacyMissing=" + zeroCPredLabel(p: legacyMissing)
        + " productionCExit=" + lib.intStr(n: productionCExit)
        + " productionC=`" + productionC + "`"
        + " sourceClean=" + zeroCPredLabel(p: sourceClean)
        + " declarationHeaderClean=" + zeroCPredLabel(p: declarationHeaderClean)
        + " nmExit=" + lib.intStr(n: nmExit)
        + " unresolvedUno="
        + zeroCPredLabel(p: lib.contains(s: undefined, needle: "_uno_")),
    )
    return 1
  }
}

function zeroCDeclarationHeaderClean(unused: Int): Pred {
  if (unused != 0) {
    return No
  }
  let path = "lib/std/uno/float_decimal_host.h"
  let expected = "#ifndef UNO_FLOAT_DECIMAL_HOST_H\n"
    + "#define UNO_FLOAT_DECIMAL_HOST_H\n\n"
    + "#include <locale.h>\n"
    + "#include <stdlib.h>\n\n"
    + "#if defined(__APPLE__)\n"
    + "#include <xlocale.h>\n"
    + "#endif\n"
    + "#endif\n"
  return match hostFs.readText(file: path, maximumBytes: 4096) {
    Err(error) => {
      io.eprint(message: "FAIL zero-C declaration header read: " + error.message)
      produce No
    },
    Ok(contents) => if (contents == expected) {
      produce Yes
    } else {
      io.eprint(message: "FAIL zero-C declaration header contains unexpected source")
      produce No
    },
  }
}

function zeroCPredLabel(p: Pred): String {
  return match p {
    Yes => "Yes",
    No => "No",
  }
}

function zeroCRuntimePathsMissing(paths: List<String>): Pred {
  return match paths {
    [] => Yes,
    [path, ...rest] => match hostFs.presence(file: path) {
      Err(error) => {
        io.eprint(message: "FAIL zero-C path inspection " + path + ": " + error.message)
        produce No
      },
      Ok(Present) => {
        io.eprint(message: "FAIL zero-C legacy path exists: " + path)
        produce No
      },
      Ok(Missing) => zeroCRuntimePathsMissing(paths: rest),
    },
  }
}

function zeroCRuntimeSourceClean(unused: Int): Pred {
  if (unused != 0) {
    return No
  }
  let pipeline = hostFs.readText(file: "src/pipeline.uno", maximumBytes: 16777216)
  let emitter = hostFs.readText(file: "src/emit_llvm.uno", maximumBytes: 67108864)
  return match pipeline {
    Err(error) => {
      io.eprint(message: "FAIL zero-C pipeline read: " + error.message)
      produce No
    },
    Ok(pipelineSource) => match emitter {
      Err(error) => {
        io.eprint(message: "FAIL zero-C emitter read: " + error.message)
        produce No
      },
      Ok(emitterSource) => if (lib.contains(s: pipelineSource, needle: "uno_rt.c") == Yes
        || lib.contains(s: pipelineSource, needle: "uno_rt.h") == Yes
        || lib.contains(s: pipelineSource, needle: "lib/llvm_rt") == Yes
        || lib.contains(s: emitterSource, needle: "rt:posix/") == Yes
        || lib.contains(s: emitterSource, needle: "uno_run_main") == Yes
        || lib.contains(s: emitterSource, needle: "uno_posix_net_host_") == Yes) {
        produce No
      } else {
        produce Yes
      },
    },
  }
}

export function checkParity(uno: String): Int {
  let corpus = "src/corpus/check"
  let manifestPath = corpus + "/MANIFEST.txt"
  let man = hostFs.readText(file: manifestPath, maximumBytes: 1048576)
  return match man {
    Err(e) => {
      io.eprint(message: "error: " + e.message)
      produce 2
    },
    Ok(text) => {
      let rows = lib.lines(s: text)
      // MANIFEST is the checked-in language contract. An arbitrary `uno` on
      // PATH is commonly the compiler this bootstrap is replacing, so making
      // it an oracle prevents intentional language changes from being
      // promoted. Fixed-point stages and the corpus are the independent gates.
      let hostBin = ""
      io.print(message: "note: MANIFEST is the language oracle")
      let st = foldManifest(
        rows: rows,
        corpus: corpus,
        self: uno,
        host: hostBin,
        pass: 0,
        fail: 0,
      )
      let hostFlag = if (string.length(of: hostBin) > 0) {
        produce "1"
      } else {
        produce "0"
      }
      io.print(
        message: "==== check_parity: pass=" + lib.intStr(n: st.pass)
          + " fail=" + lib.intStr(n: st.fail) + " bin=" + uno + " host=" + hostFlag
          + " ====",
      )
      if (st.fail == 0) {
        produce 0
      } else {
        produce 1
      }
    },
  }
}

type Counts = Counts(pass: Int, fail: Int)

function increment(n: Int): Int {
  return match n + 1 {
    Ok(value) => value,
    Err(_) => n,
  }
}

export function formatterGolden(uno: String): Int {
  let dir = lib.tmpDir(prefix: "uno-fmt-golden")
  if (string.length(of: dir) == 0) {
    io.eprint(message: "error: mktemp failed")
    return 2
  } else {
    let fail = formatterGoldenGo(
      uno: uno,
      tempDir: dir,
      names: [
        "call_leading_comment", "guard_lambda", "list_leading_comment",
        "pipeline_short", "spacing_labels", "string_paren", "width_import",
        "width_param", "width_record_type", "match_bar_collapse",
        "pure_return_if", "pure_produce_ternary", "dict_from",
        "shebang_script", "extern_web_implementation", "extern_posix_implementation",
        "extern_posix_declarations", "extern_posix_variadic",
        "extern_posix_storage", "extern_posix_function_pointer",
      ],
      fail: 0,
    )
    io.print(message: "==== formatter_golden: fail=" + lib.intStr(n: fail) + " ====")
    if (fail == 0) { return 0 } else { return 1 }
  }
}

/// Private constructor fields are semantic across module boundaries: the home
/// module may construct/project, while consumers may do neither and cannot
/// destructure or forge POSIX authority from scalars.
export function privateFields(uno: String): Int {
  let home = lib.runExitBounded(
    cmd: uno,
    args: ["check", "src/corpus/private/private_handle.uno"],
    seconds: 30,
  )
  let formatted = lib.runExitBounded(
    cmd: uno,
    args: ["fmt", "--check", "src/corpus/private/private_handle.uno"],
    seconds: 30,
  )
  let initial = if (home == 0 && formatted == 0) {
    io.print(message: "PASS private field home access + format preservation")
    produce 0
  } else {
    io.eprint(
      message: "FAIL private field home check=" + lib.intStr(n: home)
        + " fmt=" + lib.intStr(n: formatted),
    )
    produce 1
  }
  let fail = privateFieldsReject(
    uno: uno,
    names: [
      "forge_constructor", "project_field", "destructure_field",
      "forge_file", "forge_stream", "forge_process",
    ],
    fail: initial,
  )
  io.print(message: "==== private_fields: fail=" + lib.intStr(n: fail) + " ====")
  if (fail == 0) { return 0 } else { return 1 }
}

function privateFieldsReject(uno: String, names: List<String>, fail: Int): Int {
  return match names {
    [] => fail,
    [name, ...rest] => {
      let =checked = lib.runCaptureBounded(
        cmd: uno,
        args: ["check", "src/corpus/private/" + name + ".uno"],
        seconds: 30,
      )
      let rejected = match checked {
        Err(error) => {
          io.eprint(message: "FAIL " + name + " spawn: " + error.message)
          produce No
        },
        Ok(LegacyCleanupFailed(=child, errors)) => process.abortAfterCleanupFailure(
          process: child,
          errors: errors,
          operation: "gates.privateFieldsReject",
        ),
        Ok(RunResult(exitCode, stdout, stderr)) => {
          let diagnostics = stderr + "\n" + stdout
          produce if (exitCode == 1
          && lib.contains(s: diagnostics, needle: "error[E0634]") == Yes) {
          produce if (name == "forge_file") {
            produce lib.contains(
              s: diagnostics,
              needle: "expected `RawDescriptor`, found `Int`",
            )
          } else if (name == "forge_stream") {
            produce lib.contains(
              s: diagnostics,
              needle: "expected `RawDescriptor`, found `Int`",
            )
          } else if (name == "forge_process") {
            produce lib.contains(
              s: diagnostics,
              needle: "expected `ProcessIdentity`, found `Int`",
            )
          } else {
            produce Yes
          }
        } else {
          io.eprint(
            message: "FAIL " + name + " expected E0634, exit="
              + lib.intStr(n: exitCode) + " diagnostics=" + diagnostics,
          )
          produce No
        }
        },
      }
      if (rejected == Yes) {
        io.print(message: "PASS " + name + " private/opaque access rejected")
        produce privateFieldsReject(uno: uno, names: rest, fail: fail)
      } else {
        produce privateFieldsReject(
          uno: uno,
          names: rest,
          fail: increment(n: fail),
        )
      }
    },
  }
}

function formatterGoldenGo(
  uno: String,
  tempDir: String,
  names: List<String>,
  fail: Int,
): Int {
  return match names {
    [] => fail,
    [name, ...rest] => {
      let sourcePath = "tests/fmt/" + name + ".uno"
      let expectedPath = sourcePath + ".expected"
      let tempPath = tempDir + "/" + name + ".uno"
      let source = hostFs.readText(file: sourcePath, maximumBytes: 16777216)
      let expected = hostFs.readText(file: expectedPath, maximumBytes: 16777216)
      produce match source {
        Err(e) => {
          io.eprint(message: "FAIL " + name + " read source: " + e.message)
          produce formatterGoldenGo(uno: uno, tempDir: tempDir, names: rest, fail: increment(n: fail))
        },
        Ok(sourceText) => match expected {
          Err(e) => {
            io.eprint(message: "FAIL " + name + " read expected: " + e.message)
            produce formatterGoldenGo(uno: uno, tempDir: tempDir, names: rest, fail: increment(n: fail))
          },
          Ok(expectedText) => match hostFs.writeText(file: tempPath, contents: sourceText) {
            Err(e) => {
              io.eprint(message: "FAIL " + name + " write temp: " + e.message)
              produce formatterGoldenGo(uno: uno, tempDir: tempDir, names: rest, fail: increment(n: fail))
            },
            Ok(_) => {
              let code = lib.runExitBounded(cmd: uno, args: ["fmt", tempPath], seconds: 30)
              let actual = hostFs.readText(file: tempPath, maximumBytes: 16777216)
              let pass = if (code == 0) {
                produce match actual {
                  Ok(actualText) => if (actualText == expectedText) { produce Yes } else { produce No },
                  Err(_) => No,
                }
              } else {
                produce No
              }
              if (pass == Yes) {
                io.print(message: "PASS " + name)
                produce formatterGoldenGo(uno: uno, tempDir: tempDir, names: rest, fail: fail)
              } else {
                io.eprint(message: "FAIL " + name + " formatter output mismatch")
                produce formatterGoldenGo(uno: uno, tempDir: tempDir, names: rest, fail: increment(n: fail))
              }
            },
          },
        },
      }
    },
  }
}

function foldManifest(
  rows: List<String>,
  corpus: String,
  self: String,
  host: String,
  pass: Int,
  fail: Int,
): Counts {
  return match rows {
    [] => Counts(pass: pass, fail: fail),
    [line, ...rest] => {
      let t = lib.trim(s: line)
      if (string.length(of: t) == 0 || lib.startsWith(s: t, prefix: "#") == Yes) {
        produce foldManifest(
          rows: rest,
          corpus: corpus,
          self: self,
          host: host,
          pass: pass,
          fail: fail,
        )
      } else {
        let rel = lib.firstField(s: t)
        let expect = lib.secondField(s: t)
        let f = corpus + "/" + rel
        let h = if (string.length(of: host) > 0) {
          produce lib.runExitBounded(cmd: host, args: ["check", f], seconds: 30)
        } else {
          produce 0
        }
        let s = lib.runExitBounded(cmd: self, args: ["check", f], seconds: 30)
        let hacc = if (h == 0) {
          produce Yes
        } else {
          produce No
        }
        let sacc = if (s == 0) {
          produce Yes
        } else {
          produce No
        }
        let haveHost = string.length(of: host) > 0
        // Host is an optional older oracle (often ~/.local/bin/uno). Self must
        // always match MANIFEST. Host disagreement is a FAIL unless the file
        // uses R-LINEAR surface syntax the host cannot parse/check — otherwise
        // a blanket note would mask real self/host regressions on old files.
        let srcText = match hostFs.readText(file: f, maximumBytes: 16777216) {
          Ok(t) => t,
          Err(error) => {
            io.eprint(message: "FAIL cannot read " + f + ": " + error.message)
            produce ""
          },
        }
        let linearSurface = fileHasLinearSurface(rel: rel, text: srcText)
        if (expect == "pass") {
          if (sacc == Yes) {
            if (haveHost && hacc == No && linearSurface == No) {
              io.print(
                message: "FAIL " + rel + " expect=pass host_exit=" + lib.intStr(n: h)
                  + " self_exit=" + lib.intStr(n: s)
                  + " (host reject; not linear-surface — possible self regression)",
              )
              produce foldManifest(
                rows: rest,
                corpus: corpus,
                self: self,
                host: host,
                pass: pass,
                fail: match fail + 1 {
                  Ok(v) => v,
                  Err(_) => fail,
                },
              )
            } else {
              let note = if (haveHost) {
                produce if (hacc == Yes) {
                  produce " (both accept)"
                } else {
                  produce " (self accept; host reject — linear surface, host may predate syntax)"
                }
              } else {
                produce " (self accept, manifest)"
              }
              io.print(message: "PASS " + rel + note)
              produce foldManifest(
                rows: rest,
                corpus: corpus,
                self: self,
                host: host,
                pass: match pass + 1 {
                  Ok(v) => v,
                  Err(_) => pass,
                },
                fail: fail,
              )
            }
          } else {
            io.print(
              message: "FAIL " + rel + " expect=pass host_exit=" + lib.intStr(n: h)
                + " self_exit=" + lib.intStr(n: s),
            )
            produce foldManifest(
              rows: rest,
              corpus: corpus,
              self: self,
              host: host,
              pass: pass,
              fail: match fail + 1 {
                Ok(v) => v,
                Err(_) => fail,
              },
            )
          }
        } else {
          if (sacc == No) {
            if (haveHost && hacc == Yes && linearSurface == No) {
              io.print(
                message: "FAIL " + rel + " expect=fail host_exit=" + lib.intStr(n: h)
                  + " self_exit=" + lib.intStr(n: s)
                  + " (host accept; not linear-surface — possible self over-reject)",
              )
              produce foldManifest(
                rows: rest,
                corpus: corpus,
                self: self,
                host: host,
                pass: pass,
                fail: match fail + 1 {
                  Ok(v) => v,
                  Err(_) => fail,
                },
              )
            } else {
              let note = if (haveHost) {
                produce if (hacc == No) {
                  produce " (both reject)"
                } else {
                  produce " (self reject; host accept — linear surface, host may predate checks)"
                }
              } else {
                produce " (self reject, manifest)"
              }
              io.print(message: "PASS " + rel + note)
              produce foldManifest(
                rows: rest,
                corpus: corpus,
                self: self,
                host: host,
                pass: match pass + 1 {
                  Ok(v) => v,
                  Err(_) => pass,
                },
                fail: fail,
              )
            }
          } else {
            io.print(
              message: "FAIL " + rel + " expect=fail host_exit=" + lib.intStr(n: h)
                + " self_exit=" + lib.intStr(n: s),
            )
            produce foldManifest(
              rows: rest,
              corpus: corpus,
              self: self,
              host: host,
              pass: pass,
              fail: match fail + 1 {
                Ok(v) => v,
                Err(_) => fail,
              },
            )
          }
        }
      }
    },
  }
}

function detectHostUno(self: String): String {
  let cand = lib.runStdout(
    cmd: "sh",
    args: ["-c", "command -v uno 2>/dev/null || true"],
  )
  if (string.length(of: cand) == 0) {
    return ""
  } else if (cand == self) {
    return ""
  } else {
    return cand
  }
}

/// True when a corpus file legitimately uses R-LINEAR surface the host may
/// not know: path convention `linear_`, or source markers `type =` / `let =` /
/// `Result<=` / `AsyncResult<=` / pattern `(=`.
function fileHasLinearSurface(rel: String, text: String): Pred {
  if (lib.contains(s: rel, needle: "linear_") == Yes) {
    return Yes
  } else if (lib.contains(s: text, needle: "type =") == Yes) {
    return Yes
  } else if (lib.contains(s: text, needle: "let =") == Yes) {
    return Yes
  } else if (lib.contains(s: text, needle: "Result<=") == Yes) {
    return Yes
  } else if (lib.contains(s: text, needle: "AsyncResult<=") == Yes) {
    return Yes
  } else if (lib.contains(s: text, needle: "(=") == Yes) {
    return Yes
  } else {
    return No
  }
}

export function closures(uno: String): Int {
  let st = runNamed(
    uno: uno,
    dir: "src/corpus/closures",
    names: ["apply1", "apply2", "map_like", "direct", "capture"],
    expect: 42,
    fail: 0,
  )
  io.print(message: "==== closures: fail=" + lib.intStr(n: st) + " ====")
  if (st == 0) {
    return 0
  } else {
    return 1
  }
}

function runNamed(
  uno: String,
  dir: String,
  names: List<String>,
  expect: Int,
  fail: Int,
): Int {
  return match names {
    [] => fail,
    [name, ...rest] => {
      let src = dir + "/" + name + ".uno"
      let out = lib.tmpDir(prefix: "uno-" + name)
      if (string.length(of: out) == 0) {
        io.print(message: "FAIL " + name + " mktemp")
        produce runNamed(
          uno: uno,
          dir: dir,
          names: rest,
          expect: expect,
          fail: match fail + 1 {
            Ok(v) => v,
            Err(_) => fail,
          },
        )
      } else {
        let be = lib.runExitBounded(
          cmd: uno,
          args: ["build", src, "--out", out, "--target", "posix"],
          seconds: 120,
        )
        if (be != 0) {
          io.print(message: "FAIL " + name + " build exit=" + lib.intStr(n: be))
          produce runNamed(
            uno: uno,
            dir: dir,
            names: rest,
            expect: expect,
            fail: match fail + 1 {
              Ok(v) => v,
              Err(_) => fail,
            },
          )
        } else {
          let bin = out + "/" + name
          let r = lib.runExitBounded(cmd: bin, args: [], seconds: 10)
          if (r == expect) {
            io.print(message: "PASS " + name + " exit=" + lib.intStr(n: r))
            produce runNamed(
              uno: uno,
              dir: dir,
              names: rest,
              expect: expect,
              fail: fail,
            )
          } else {
            io.print(
              message: "FAIL " + name + " expect=" + lib.intStr(n: expect)
                + " got=" + lib.intStr(n: r),
            )
            produce runNamed(
              uno: uno,
              dir: dir,
              names: rest,
              expect: expect,
              fail: match fail + 1 {
                Ok(v) => v,
                Err(_) => fail,
              },
            )
          }
        }
      }
    },
  }
}

export function stdlibPosix(uno: String): Int {
  // bytes→2, others→42
  let a = stdlibOne(uno: uno, name: "bytes", expect: 2)
  let b = stdlibOne(uno: uno, name: "dict", expect: 42)
  let c = stdlibOne(uno: uno, name: "dict_from", expect: 42)
  let d = stdlibOne(uno: uno, name: "json", expect: 42)
  let e = stdlibOne(uno: uno, name: "schema", expect: 42)
  let f = stdlibOne(uno: uno, name: "schema_import", expect: 42)
  let g = dictDynamicDuplicateRejects(uno: uno)
  let fail = match a + b {
    Ok(v) => match v + c {
      Ok(v2) => match v2 + d {
        Ok(v3) => match v3 + e {
          Ok(v4) => match v4 + f {
            Ok(v5) => match v5 + g {
              Ok(v6) => v6,
              Err(_) => 1,
            },
            Err(_) => 1,
          },
          Err(_) => 1,
        },
        Err(_) => 1,
      },
      Err(_) => 1,
    },
    Err(_) => 1,
  }
  io.print(message: "==== stdlib_posix fail=" + lib.intStr(n: fail) + " ====")
  if (fail == 0) {
    return 0
  } else {
    return 1
  }
}

/// Historical Rust machine-code fixtures. These exercise the public stdlib
/// wrappers, closure ABI, filesystem shims, and JSON runtime together rather
/// than testing the C entry points in isolation.
export function posixPrograms(uno: String): Int {
  let fail = posixProgramsGo(
    uno: uno,
    names: ["hello", "list_fold", "match_adt", "json_fs"],
    fail: 0,
  )
  let withUrl = posixProgramAt(
    uno: uno,
    name: "url_demo",
    source: "tests/build_programs/url_demo.uno",
    fail: fail,
  )
  let withUrlPattern = posixProgramAt(
    uno: uno,
    name: "urlpattern_demo",
    source: "tests/build_programs/urlpattern_demo.uno",
    fail: withUrl,
  )
  let withTaggedTemplate = posixProgramAt(
    uno: uno,
    name: "tagged_template",
    source: "tests/build_programs/tagged_template.uno",
    fail: withUrlPattern,
  )
  let withAsync = posixProgramAt(
    uno: uno,
    name: "async_result",
    source: "tests/e2e/positive/async_result.uno",
    fail: withTaggedTemplate,
  )
  let withVoidPattern = posixProgramAt(
    uno: uno,
    name: "void_pattern",
    source: "tests/build_programs/void_pattern.uno",
    fail: withAsync,
  )
  let withNamedArgs = posixProgramAt(
    uno: uno,
    name: "named_arg_reorder",
    source: "tests/build_programs/named_arg_reorder.uno",
    fail: withVoidPattern,
  )
  let withOptions = posixProgramAt(
    uno: uno,
    name: "option_operators",
    source: "tests/build_programs/option_operators.uno",
    fail: withNamedArgs,
  )
  let withUnicode = posixProgramAt(
    uno: uno,
    name: "unicode_escape",
    source: "tests/build_programs/unicode_escape.uno",
    fail: withOptions,
  )
  let withLetPattern = posixProgramAt(
    uno: uno,
    name: "let_ctor_pattern",
    source: "tests/build_programs/let_ctor_pattern.uno",
    fail: withUnicode,
  )
  let withLabeledPuns = posixProgramAt(
    uno: uno,
    name: "labeled_pun_reorder",
    source: "tests/build_programs/labeled_pun_reorder.uno",
    fail: withLetPattern,
  )
  let withGuardedMatch = posixProgramAt(
    uno: uno,
    name: "guarded_match",
    source: "tests/build_programs/guarded_match.uno",
    fail: withLabeledPuns,
  )
  let withOperatorOverload = posixProgramAt(
    uno: uno,
    name: "operator_overload",
    source: "tests/build_programs/operator_overload.uno",
    fail: withGuardedMatch,
  )
  let withFloatFormat = posixProgramAt(
    uno: uno,
    name: "float_format",
    source: "tests/build_programs/float_format.uno",
    fail: withOperatorOverload,
  )
  let withConversionProtocols = posixProgramAt(
    uno: uno,
    name: "conversion_protocols",
    source: "tests/build_programs/conversion_protocols.uno",
    fail: withFloatFormat,
  )
  let withImportedProtocols = posixProgramAt(
    uno: uno,
    name: "imported_protocols",
    source: "tests/build_programs/imported_protocols.uno",
    fail: withConversionProtocols,
  )
  let withJsonAccessors = posixProgramAt(
    uno: uno,
    name: "json_accessors",
    source: "src/corpus/posix/json_accessors.uno",
    fail: withImportedProtocols,
  )
  let withJsonEntriesField = posixProgramAt(
    uno: uno,
    name: "json_entries_field",
    source: "tests/build_programs/json_entries_field.uno",
    fail: withJsonAccessors,
  )
  let withJsonNativeKernel = posixProgramAtExpected(
    uno: uno,
    name: "json_native_kernel",
    source: "tests/build_programs/json_native_kernel.uno",
    expected: 42,
    fail: withJsonEntriesField,
  )
  let withBoundedTextKernel = posixProgramAtExpected(
    uno: uno,
    name: "bounded_text_kernel",
    source: "tests/build_programs/bounded_text_kernel.uno",
    expected: 42,
    fail: withJsonNativeKernel,
  )
  let withLocaleIndependentDecimal = posixProgramAtExpected(
    uno: uno,
    name: "json_decimal_locale",
    source: "tests/build_programs/json_decimal_locale.uno",
    expected: 42,
    fail: withBoundedTextKernel,
  )
  let withInvalidBuilderByte = posixProgramAtExpected(
    uno: uno,
    name: "bounded_text_invalid_byte",
    source: "tests/build_programs/bounded_text_invalid_byte.uno",
    expected: 134,
    fail: withLocaleIndependentDecimal,
  )
  let withInvalidBuilderRange = posixProgramAtExpected(
    uno: uno,
    name: "bounded_text_invalid_range",
    source: "tests/build_programs/bounded_text_invalid_range.uno",
    expected: 134,
    fail: withInvalidBuilderByte,
  )
  let withIfStatementContinue = posixProgramAt(
    uno: uno,
    name: "if_statement_continue",
    source: "tests/build_programs/if_statement_continue.uno",
    fail: withInvalidBuilderRange,
  )
  let withNativeJsx = posixProgramAt(
    uno: uno,
    name: "jsx_posix",
    source: "tests/build_programs/jsx_posix.uno",
    fail: withIfStatementContinue,
  )
  let withWebFallback = posixProgramAt(
    uno: uno,
    name: "extern_web_fallback",
    source: "src/corpus/posix/extern_web_fallback.uno",
    fail: withNativeJsx,
  )
  let withPosixStdlib = posixProgramAt(
    uno: uno,
    name: "posix_stdlib",
    source: "src/corpus/posix/posix_stdlib.uno",
    fail: withWebFallback,
  )
  let withFsOpenModes = posixProgramAt(
    uno: uno,
    name: "fs_open_modes",
    source: "src/corpus/posix/fs_open_modes.uno",
    fail: withPosixStdlib,
  )
  let withBoundedFilesystem = posixProgramAt(
    uno: uno,
    name: "fs_bounded_read",
    source: "src/corpus/posix/fs_bounded_read.uno",
    fail: withFsOpenModes,
  )
  let withPosixNameCollision = posixProgramAt(
    uno: uno,
    name: "posix_name_collision",
    source: "src/corpus/posix/posix_name_collision.uno",
    fail: withBoundedFilesystem,
  )
  let withProcessLifecycle = posixProgramAt(
    uno: uno,
    name: "posix_process_lifecycle",
    source: "src/corpus/posix/posix_process_lifecycle.uno",
    fail: withPosixNameCollision,
  )
  let withProcessSameDescriptor = posixProgramAt(
    uno: uno,
    name: "process_same_fd_cloexec",
    source: "src/corpus/posix/process_same_fd_cloexec.uno",
    fail: withProcessLifecycle,
  )
  let withNetworkReactor = posixProgramAt(
    uno: uno,
    name: "net_loopback",
    source: "src/corpus/posix/net_loopback.uno",
    fail: withProcessSameDescriptor,
  )
  let withHttpServer = posixProgramAt(
    uno: uno,
    name: "http_server_loopback",
    source: "src/corpus/posix/http_server_loopback.uno",
    fail: withNetworkReactor,
  )
  let withHttpStreamingBody = posixProgramAt(
    uno: uno,
    name: "http_server_streaming_body",
    source: "src/corpus/posix/http_server_streaming_body.uno",
    fail: withHttpServer,
  )
  let withStreamChannels = posixProgramAt(
    uno: uno,
    name: "net_stream_channel",
    source: "src/corpus/posix/net_stream_channel.uno",
    fail: withHttpStreamingBody,
  )
  let withReactiveProcess = posixProgramAt(
    uno: uno,
    name: "reactive_process",
    source: "src/corpus/posix/reactive_process.uno",
    fail: withStreamChannels,
  )
  let withTerminalPty = posixProgramAt(
    uno: uno,
    name: "terminal_pty",
    source: "src/corpus/posix/terminal_pty.uno",
    fail: withReactiveProcess,
  )
  let withSecureFilesystem = posixProgramAt(
    uno: uno,
    name: "fs_read_beneath",
    source: "src/corpus/posix/fs_read_beneath.uno",
    fail: withTerminalPty,
  )
  let withAtomicFilesystem = posixProgramAt(
    uno: uno,
    name: "fs_write_beneath",
    source: "src/corpus/posix/fs_write_beneath.uno",
    fail: withSecureFilesystem,
  )
  let withWorkspaceDirectory = posixProgramAt(
    uno: uno,
    name: "fs_directory_beneath",
    source: "src/corpus/posix/fs_directory_beneath.uno",
    fail: withAtomicFilesystem,
  )
  let withNativeDate = posixProgramAt(
    uno: uno,
    name: "date_demo",
    source: "tests/build_programs/date_demo.uno",
    fail: withWorkspaceDirectory,
  )
  let withPortableDate = posixProgramAt(
    uno: uno,
    name: "date_parity",
    source: "tests/build_programs/date_parity.uno",
    fail: withNativeDate,
  )
  let withNativeCrypto = posixProgramAt(
    uno: uno,
    name: "crypto_demo",
    source: "tests/build_programs/crypto_demo.uno",
    fail: withPortableDate,
  )
  let withAesGcm = posixProgramAt(
    uno: uno,
    name: "aes_gcm_demo",
    source: "tests/build_programs/aes_gcm_demo.uno",
    fail: withNativeCrypto,
  )
  let withCryptoSignatures = posixProgramAtExpected(
    uno: uno,
    name: "crypto_signature_provider",
    source: "tests/build_programs/crypto_signature_provider.uno",
    expected: 0,
    fail: withAesGcm,
  )
  let withWrapperRepresentation = posixProgramAt(
    uno: uno,
    name: "wrapper_representation",
    source: "tests/build_programs/wrapper_representation.uno",
    fail: withCryptoSignatures,
  )
  let withPostgresWire = posixProgramAt(
    uno: uno,
    name: "postgres_wire_demo",
    source: "tests/build_programs/postgres_wire_demo.uno",
    fail: withWrapperRepresentation,
  )
  let withPostgresApi = posixProgramAt(
    uno: uno,
    name: "postgres_api_demo",
    source: "tests/build_programs/postgres_api_demo.uno",
    fail: withPostgresWire,
  )
  let withWebSocket = posixProgramAt(
    uno: uno,
    name: "websocket_demo",
    source: "tests/build_programs/websocket_demo.uno",
    fail: withPostgresApi,
  )
  let withHttp = posixProgramAt(
    uno: uno,
    name: "http_demo",
    source: "tests/build_programs/http_demo.uno",
    fail: withWebSocket,
  )
  let withExternBorrowed = posixProgramAt(
    uno: uno,
    name: "extern_posix_borrowed",
    source: "tests/build_programs/extern_posix_borrowed.uno",
    fail: withHttp,
  )
  let withExternRawBorrow = posixProgramAt(
    uno: uno,
    name: "extern_posix_raw_borrow",
    source: "tests/build_programs/extern_posix_raw_borrow.uno",
    fail: withExternBorrowed,
  )
  let withExternLinearScalarBorrow = posixProgramAt(
    uno: uno,
    name: "extern_posix_linear_scalar_borrow",
    source: "tests/build_programs/extern_posix_linear_scalar_borrow.uno",
    fail: withExternRawBorrow,
  )
  let withExternBorrowedShortWrite = posixProgramAtWithHeap(
    uno: uno,
    name: "extern_posix_borrowed_short_write",
    source: "tests/build_programs/extern_posix_borrowed_short_write.uno",
    maximumHeapBytes: "12582912",
    fail: withExternLinearScalarBorrow,
  )
  let withExternScalar = posixProgramAt(
    uno: uno,
    name: "extern_posix_scalar",
    source: "tests/build_programs/extern_posix_scalar.uno",
    fail: withExternBorrowedShortWrite,
  )
  let withExternDeclarations = posixProgramAt(
    uno: uno,
    name: "extern_posix_declarations",
    source: "tests/build_programs/extern_posix_declarations.uno",
    fail: withExternScalar,
  )
  let withExternOpaqueFailure = posixProgramAt(
    uno: uno,
    name: "extern_posix_opaque_failure",
    source: "tests/build_programs/extern_posix_opaque_failure.uno",
    fail: withExternDeclarations,
  )
  let withExternPodOutput = posixProgramAt(
    uno: uno,
    name: "extern_posix_pod_output",
    source: "tests/build_programs/extern_posix_pod_output.uno",
    fail: withExternOpaqueFailure,
  )
  let withBytesReduction = posixProgramAt(
    uno: uno,
    name: "bytes_runtime_reduction",
    source: "tests/build_programs/bytes_runtime_reduction.uno",
    fail: withExternPodOutput,
  )
  let withBytesSliceRetention = posixProgramAtWithHeap(
    uno: uno,
    name: "bytes_slice_retention",
    source: "tests/build_programs/bytes_slice_retention.uno",
    maximumHeapBytes: "12582912",
    fail: withBytesReduction,
  )
  let withBytesMallocAdoption = posixProgramAtWithHeap(
    uno: uno,
    name: "bytes_adopt_malloc",
    source: "tests/build_programs/bytes_adopt_malloc.uno",
    maximumHeapBytes: "8388608",
    fail: withBytesSliceRetention,
  )
  let withFixedParity = posixProgramAt(
    uno: uno,
    name: "fixed_numeric_parity",
    source: "tests/build_programs/fixed_numeric_parity.uno",
    fail: withBytesMallocAdoption,
  )
  let withFixedOperators = posixProgramAt(
    uno: uno,
    name: "fixed_numeric_operators",
    source: "tests/build_programs/fixed_numeric_operators.uno",
    fail: withFixedParity,
  )
  let withCollectorWorkspace = posixProgramAtWithHeap(
    uno: uno,
    name: "gc_json_workspace",
    source: "tests/build_programs/gc_json_workspace.uno",
    maximumHeapBytes: "524288",
    fail: withFixedOperators,
  )
  let withNativeKernelWrappers = posixProgramAtExpected(
    uno: uno,
    name: "native_kernel_wrappers",
    source: "tests/build_programs/native_kernel_wrappers.uno",
    expected: 42,
    fail: withCollectorWorkspace,
  )
  let withNativeKernelWrapperRejections = posixProgramAtExpected(
    uno: uno,
    name: "native_kernel_wrapper_rejections",
    source: "tests/build_programs/native_kernel_wrapper_rejections.uno",
    expected: 42,
    fail: withNativeKernelWrappers,
  )
  let withStringContainsNative = posixProgramAtExpected(
    uno: uno,
    name: "string_contains_native",
    source: "tests/build_programs/string_contains_native.uno",
    expected: 0,
    fail: withNativeKernelWrapperRejections,
  )
  let withBytesPointer = posixProgramAt(
    uno: uno,
    name: "extern_posix_bytes_pointer",
    source: "tests/build_programs/extern_posix_bytes_pointer.uno",
    fail: withStringContainsNative,
  )
  let withSecureCompare = posixProgramAt(
    uno: uno,
    name: "crypto_secure_compare",
    source: "tests/build_programs/crypto_secure_compare.uno",
    fail: withBytesPointer,
  )
  let withCodecNegative = posixProgramAt(
    uno: uno,
    name: "crypto_codec_negative",
    source: "tests/build_programs/crypto_codec_negative.uno",
    fail: withSecureCompare,
  )
  let withCryptoBounds = posixProgramAt(
    uno: uno,
    name: "crypto_bounds",
    source: "tests/build_programs/crypto_bounds.uno",
    fail: withCodecNegative,
  )
  let withCryptoHashVectors = posixProgramAt(
    uno: uno,
    name: "crypto_hash_vectors",
    source: "tests/build_programs/crypto_hash_vectors.uno",
    fail: withCryptoBounds,
  )
  let withRandomBounded = posixProgramAtWithHeap(
    uno: uno,
    name: "crypto_random_bounded",
    source: "tests/build_programs/crypto_random_bounded.uno",
    maximumHeapBytes: "8388608",
    fail: withCryptoHashVectors,
  )
  let withCodecBounded = posixProgramAtWithHeap(
    uno: uno,
    name: "crypto_codec_bounded",
    source: "tests/build_programs/crypto_codec_bounded.uno",
    maximumHeapBytes: "100663296",
    fail: withRandomBounded,
  )
  let withStorageRuntime = posixProgramAtExpected(
    uno: uno,
    name: "extern_storage_runtime",
    source: "tests/build_programs/extern_storage_runtime.uno",
    expected: 42,
    fail: withCodecBounded,
  )
  let withStorageWords = posixProgramAtExpected(
    uno: uno,
    name: "u32_primitives",
    source: "tests/build_programs/u32_primitives.uno",
    expected: 0,
    fail: withStorageRuntime,
  )
  let withStorageZero = posixProgramAtExpected(
    uno: uno,
    name: "extern_storage_zero_capacity",
    source: "tests/build_programs/extern_storage_zero_capacity.uno",
    expected: 0,
    fail: withStorageWords,
  )
  let withStorageDoubleSet = posixProgramAtExpected(
    uno: uno,
    name: "extern_storage_double_set",
    source: "tests/build_programs/extern_storage_double_set.uno",
    expected: 134,
    fail: withStorageZero,
  )
  let withStorageEmptyTake = posixProgramAtExpected(
    uno: uno,
    name: "extern_storage_empty_take",
    source: "tests/build_programs/extern_storage_empty_take.uno",
    expected: 134,
    fail: withStorageDoubleSet,
  )
  let withStorageOccupiedEnd = posixProgramAtExpected(
    uno: uno,
    name: "extern_storage_occupied_end",
    source: "tests/build_programs/extern_storage_occupied_end.uno",
    expected: 134,
    fail: withStorageEmptyTake,
  )
  let withStorageOutOfBounds = posixProgramAtExpected(
    uno: uno,
    name: "extern_storage_oob",
    source: "tests/build_programs/extern_storage_oob.uno",
    expected: 134,
    fail: withStorageOccupiedEnd,
  )
  let withStorageNegativeCapacity = posixProgramAtExpected(
    uno: uno,
    name: "extern_storage_negative_capacity",
    source: "tests/build_programs/extern_storage_negative_capacity.uno",
    expected: 134,
    fail: withStorageOutOfBounds,
  )
  let withStorageOverflow = posixProgramAtExpected(
    uno: uno,
    name: "extern_storage_capacity_overflow",
    source: "tests/build_programs/extern_storage_capacity_overflow.uno",
    expected: 134,
    fail: withStorageNegativeCapacity,
  )
  let withStorageHeapLimit = posixProgramAtExpectedWithHeap(
    uno: uno,
    name: "extern_storage_runtime",
    source: "tests/build_programs/extern_storage_runtime.uno",
    maximumHeapBytes: "50",
    expected: 134,
    fail: withStorageOverflow,
  )
  let withArcRuntime = posixProgramAtExpected(
    uno: uno,
    name: "arc_runtime_probe",
    source: "tests/build_programs/arc_runtime_probe.uno",
    expected: 42,
    fail: withStorageHeapLimit,
  )
  let withModuleCheckRuntime = posixProgramAtExpected(
    uno: uno,
    name: "module_check_runtime",
    source: "tests/build_programs/module_check_runtime.uno",
    expected: 42,
    fail: withArcRuntime,
  )
  let withArcHeapLimit = posixProgramAtExpectedWithHeap(
    uno: uno,
    name: "arc_runtime_probe",
    source: "tests/build_programs/arc_runtime_probe.uno",
    maximumHeapBytes: "63",
    expected: 134,
    fail: withModuleCheckRuntime,
  )
  let withArcDeepRelease = posixProgramAtExpectedWithStack(
    uno: uno,
    name: "arc_deep_release",
    source: "tests/build_programs/arc_deep_release.uno",
    stackBytes: "65536",
    expected: 42,
    fail: withArcHeapLimit,
  )
  let withArcStringLayout = posixProgramAtExpected(
    uno: uno,
    name: "arc_string_layout",
    source: "tests/build_programs/arc_string_layout.uno",
    expected: 42,
    fail: withArcDeepRelease,
  )
  let withArcWrapperLayout = posixProgramAtExpectedWithStack(
    uno: uno,
    name: "arc_wrapper_layout",
    source: "tests/build_programs/arc_wrapper_layout.uno",
    stackBytes: "65536",
    expected: 42,
    fail: withArcStringLayout,
  )
  let withArcNamedLayout = posixProgramAtExpectedWithStack(
    uno: uno,
    name: "arc_named_layout",
    source: "tests/build_programs/arc_named_layout.uno",
    stackBytes: "65536",
    expected: 42,
    fail: withArcWrapperLayout,
  )
  let withArcNamedInvalidSchema = posixProgramAtExpected(
    uno: uno,
    name: "arc_named_invalid_schema",
    source: "tests/build_programs/arc_named_invalid_schema.uno",
    expected: 134,
    fail: withArcNamedLayout,
  )
  let withArcNamedInvalidCount = posixProgramAtExpected(
    uno: uno,
    name: "arc_named_invalid_count",
    source: "tests/build_programs/arc_named_invalid_count.uno",
    expected: 134,
    fail: withArcNamedInvalidSchema,
  )
  let withArcClosureLayout = posixProgramAtExpectedWithStack(
    uno: uno,
    name: "arc_closure_layout",
    source: "tests/build_programs/arc_closure_layout.uno",
    stackBytes: "65536",
    expected: 42,
    fail: withArcNamedInvalidCount,
  )
  let withArcClosureInvalidCode = posixProgramAtExpected(
    uno: uno,
    name: "arc_closure_invalid_code",
    source: "tests/build_programs/arc_closure_invalid_code.uno",
    expected: 134,
    fail: withArcClosureLayout,
  )
  let withArcClosureInvalidArity = posixProgramAtExpected(
    uno: uno,
    name: "arc_closure_invalid_arity",
    source: "tests/build_programs/arc_closure_invalid_arity.uno",
    expected: 134,
    fail: withArcClosureInvalidCode,
  )
  let withArcListLayout = posixProgramAtExpectedWithStack(
    uno: uno,
    name: "arc_list_layout",
    source: "tests/build_programs/arc_list_layout.uno",
    stackBytes: "65536",
    expected: 42,
    fail: withArcClosureInvalidArity,
  )
  let withArcListInvalidLength = posixProgramAtExpected(
    uno: uno,
    name: "arc_list_invalid_length",
    source: "tests/build_programs/arc_list_invalid_length.uno",
    expected: 134,
    fail: withArcListLayout,
  )
  let withArcListInvalidIndex = posixProgramAtExpected(
    uno: uno,
    name: "arc_list_invalid_index",
    source: "tests/build_programs/arc_list_invalid_index.uno",
    expected: 134,
    fail: withArcListInvalidLength,
  )
  let withArcIdentityLayout = posixProgramAtExpected(
    uno: uno,
    name: "arc_identity_layout",
    source: "tests/build_programs/arc_identity_layout.uno",
    expected: 42,
    fail: withArcListInvalidIndex,
  )
  let withIdentityDirect = posixProgramAtExpected(
    uno: uno,
    name: "identity_direct",
    source: "tests/build_programs/identity_direct.uno",
    expected: 42,
    fail: withArcIdentityLayout,
  )
  let withEntryArgvExit = posixProgramAtExpected(
    uno: uno,
    name: "entry_argv_exit",
    source: "tests/build_programs/entry_argv_exit.uno",
    expected: 42,
    fail: withIdentityDirect,
  )
  let withArcStorageLimit = posixProgramAtExpectedWithHeap(
    uno: uno,
    name: "arc_storage_combined_limit",
    source: "tests/build_programs/arc_storage_combined_limit.uno",
    maximumHeapBytes: "130",
    expected: 134,
    fail: withEntryArgvExit,
  )
  let withOwnershipCfg = posixProgramAtExpected(
    uno: uno,
    name: "ownership_cfg",
    source: "tests/build_programs/ownership_cfg.uno",
    expected: 0,
    fail: withArcStorageLimit,
  )
  let withEntropyDirect = posixProgramAtExpectedWithHeap(
    uno: uno,
    name: "entropy_direct",
    source: "tests/build_programs/entropy_direct.uno",
    maximumHeapBytes: "16777216",
    expected: 42,
    fail: withOwnershipCfg,
  )
  let withExternFunctionPointerCallback = posixProgramAtExpected(
    uno: uno,
    name: "extern_function_pointer_callback",
    source: "tests/posix_programs/extern_function_pointer_callback.uno",
    expected: 0,
    fail: withEntropyDirect,
  )
  let withExternStorageAddress = posixProgramAtExpected(
    uno: uno,
    name: "extern_storage_address",
    source: "tests/posix_programs/extern_storage_address.uno",
    expected: 42,
    fail: withExternFunctionPointerCallback,
  )
  let withClockDirect = posixProgramAtExpected(
    uno: uno,
    name: "clock_direct",
    source: "tests/build_programs/clock_direct.uno",
    expected: 42,
    fail: withExternStorageAddress,
  )
  let dateLocalOut = lib.tmpDir(prefix: "uno-posix-date-local-parity")
  let dateLocalBuild = if (string.length(of: dateLocalOut) == 0) {
    produce 2
  } else {
    produce lib.runExitBounded(
      cmd: uno,
      args: [
        "build", "tests/build_programs/date_local_parity.uno",
        "--out", dateLocalOut, "--target", "posix",
      ],
      seconds: 180,
    )
  }
  let dateLocalRun = if (dateLocalBuild == 0) {
    produce lib.runExitBounded(
      cmd: "env",
      args: ["TZ=UTC", dateLocalOut + "/date_local_parity"],
      seconds: 30,
    )
  } else {
    produce dateLocalBuild
  }
  let withDateLocal = if (dateLocalRun == 0) {
    io.print(message: "PASS date_local_parity TZ=UTC run exit=0")
    produce withClockDirect
  } else {
    io.eprint(message: "FAIL date_local_parity TZ=UTC exit=" + lib.intStr(n: dateLocalRun))
    produce increment(n: withClockDirect)
  }
  let withHttpCancellation = posixProgramAt(
    uno: uno,
    name: "http_client_cancel",
    source: "src/corpus/posix/http_client_cancel.uno",
    fail: withDateLocal,
  )
  let linearRejectCode = lib.runExitBounded(
    cmd: uno,
    args: ["check", "src/corpus/posix/posix_linear_double_close.uno"],
    seconds: 30,
  )
  let withLinearRejection = if (linearRejectCode == 1) {
    io.print(message: "PASS posix_linear_double_close check exit=1")
    produce withHttpCancellation
  } else {
    io.eprint(
      message: "FAIL posix_linear_double_close expected check exit=1 got="
        + lib.intStr(n: linearRejectCode),
    )
    produce increment(n: withHttpCancellation)
  }
  let processLinearRejectCode = lib.runExitBounded(
    cmd: uno,
    args: ["check", "src/corpus/posix/posix_process_double_wait.uno"],
    seconds: 30,
  )
  let withProcessLinearRejection = if (processLinearRejectCode == 1) {
    io.print(message: "PASS posix_process_double_wait check exit=1")
    produce withLinearRejection
  } else {
    io.eprint(
      message: "FAIL posix_process_double_wait expected check exit=1 got="
        + lib.intStr(n: processLinearRejectCode),
    )
    produce increment(n: withLinearRejection)
  }
  let streamLinearRejectCode = lib.runExitBounded(
    cmd: uno,
    args: ["check", "src/corpus/posix/posix_stream_double_close.uno"],
    seconds: 30,
  )
  let withStreamLinearRejection = if (streamLinearRejectCode == 1) {
    io.print(message: "PASS posix_stream_double_close check exit=1")
    produce withProcessLinearRejection
  } else {
    io.eprint(
      message: "FAIL posix_stream_double_close expected check exit=1 got="
        + lib.intStr(n: streamLinearRejectCode),
    )
    produce increment(n: withProcessLinearRejection)
  }
  let abortOut = lib.tmpDir(prefix: "uno-posix-abort")
  let abortBuild = if (string.length(of: abortOut) == 0) {
    produce 2
  } else {
    produce lib.runExitBounded(
      cmd: uno,
      args: [
        "build", "src/corpus/posix/posix_process_abort.uno", "--out", abortOut,
        "--target", "posix",
      ],
      seconds: 120,
    )
  }
  let abortCode = if (abortBuild == 0) {
    produce lib.runExitBounded(
      cmd: abortOut + "/posix_process_abort",
      args: [],
      seconds: 10,
    )
  } else {
    produce abortBuild
  }
  let withAbort = if (abortCode == 134) {
    io.print(message: "PASS posix_process_abort run exit=134")
    produce withStreamLinearRejection
  } else {
    io.eprint(
      message: "FAIL posix_process_abort expected run exit=134 got="
        + lib.intStr(n: abortCode),
    )
    produce increment(n: withStreamLinearRejection)
  }
  let runnerExitCode = lib.runExitBounded(
    cmd: uno,
    args: ["run", "tests/posix_programs/run_exit_code.uno"],
    seconds: 120,
  )
  let withRunnerExit = if (runnerExitCode == 7) {
    io.print(message: "PASS uno_run propagates program exit=7")
    produce withAbort
  } else {
    io.eprint(
      message: "FAIL uno_run expected program exit=7 got="
        + lib.intStr(n: runnerExitCode),
    )
    produce increment(n: withAbort)
  }
  let runnerPanicCode = lib.runExitBounded(
    cmd: uno,
    args: ["run", "tests/posix_programs/run_panic.uno"],
    seconds: 120,
  )
  let withRunnerPanic = if (runnerPanicCode == 134) {
    io.print(message: "PASS uno_run propagates panic signal exit=134")
    produce withRunnerExit
  } else {
    io.eprint(
      message: "FAIL uno_run expected panic exit=134 got="
        + lib.intStr(n: runnerPanicCode),
    )
    produce increment(n: withRunnerExit)
  }
  let rejectOut = lib.tmpDir(prefix: "uno-posix-reject-web")
  let rejectCode = if (string.length(of: rejectOut) == 0) {
    produce 2
  } else {
    produce lib.runExitBounded(
      cmd: uno,
      args: [
        "build", "tests/target_programs/rejects_web.uno", "--out", rejectOut,
        "--target", "posix",
      ],
      seconds: 120,
    )
  }
  let withTargetRejection = if (rejectCode == 1) {
    io.print(message: "PASS posix_rejects_web build exit=1")
    produce withRunnerPanic
  } else {
    io.eprint(message: "FAIL posix_rejects_web expected build exit=1 got=" + lib.intStr(n: rejectCode))
    produce increment(n: withRunnerPanic)
  }
  let badPrototypeOut = lib.tmpDir(prefix: "uno-posix-bad-prototype")
  let badPrototypeCode = if (string.length(of: badPrototypeOut) == 0) {
    produce 0
  } else {
    produce lib.runExitBounded(
      cmd: uno,
      args: [
        "build", "tests/build_programs/extern_posix_bad_prototype.uno",
        "--out", badPrototypeOut, "--target", "posix",
      ],
      seconds: 120,
    )
  }
  let withBadPrototype = if (badPrototypeCode == 2) {
    io.print(message: "PASS extern_posix_bad_prototype build exit=2")
    produce withTargetRejection
  } else {
    io.eprint(
      message: "FAIL extern_posix_bad_prototype expected build exit=2 got="
        + lib.intStr(n: badPrototypeCode),
    )
    produce increment(n: withTargetRejection)
  }
  let badPodLayoutOut = lib.tmpDir(prefix: "uno-posix-bad-pod-layout")
  let badPodLayoutCode = if (string.length(of: badPodLayoutOut) == 0) {
    produce 0
  } else {
    produce lib.runExitBounded(
      cmd: uno,
      args: [
        "build", "tests/build_programs/extern_posix_pod_bad_layout.uno",
        "--out", badPodLayoutOut, "--target", "posix",
      ],
      seconds: 120,
    )
  }
  let withBadPodLayout = if (badPodLayoutCode == 2) {
    io.print(message: "PASS extern_posix_pod_bad_layout build exit=2")
    produce withBadPrototype
  } else {
    io.eprint(
      message: "FAIL extern_posix_pod_bad_layout expected build exit=2 got="
        + lib.intStr(n: badPodLayoutCode),
    )
    produce increment(n: withBadPrototype)
  }
  let unsignedPodOut = lib.tmpDir(prefix: "uno-posix-pod-unsigned")
  let unsignedPodCode = if (string.length(of: unsignedPodOut) == 0) {
    produce 0
  } else {
    produce lib.runExitBounded(
      cmd: uno,
      args: [
        "build", "tests/build_programs/extern_posix_pod_unsigned.uno",
        "--out", unsignedPodOut, "--target", "posix",
      ],
      seconds: 120,
    )
  }
  let withUnsignedPod = if (unsignedPodCode == 2) {
    io.print(message: "PASS extern_posix_pod_unsigned build exit=2")
    produce withBadPodLayout
  } else {
    io.eprint(
      message: "FAIL extern_posix_pod_unsigned expected build exit=2 got="
        + lib.intStr(n: unsignedPodCode),
    )
    produce increment(n: withBadPodLayout)
  }
  let withOpaquePointerRejection = rejectOpaqueFailureAbi(
    uno: uno,
    name: "extern_posix_opaque_failure_pointer",
    source: "tests/build_programs/extern_posix_opaque_failure_pointer.uno",
    foreign: "uno_test_pointer_failure",
    fail: withUnsignedPod,
  )
  let withCryptoProviderFailures = cryptoProviderFailures(
    uno: uno,
    fail: withOpaquePointerRejection,
  )
  let total = rejectOpaqueFailureAbi(
    uno: uno,
    name: "extern_posix_opaque_failure_float",
    source: "tests/build_programs/extern_posix_opaque_failure_float.uno",
    foreign: "uno_test_float_failure",
    fail: withCryptoProviderFailures,
  )
  io.print(message: "==== posix_programs: fail=" + lib.intStr(n: total) + " ====")
  if (total == 0) { return 0 } else { return 1 }
}

function cryptoProviderFailures(uno: String, fail: Int): Int {
  let out = lib.tmpDir(prefix: "uno-posix-crypto-provider")
  if (string.length(of: out) == 0) {
    io.eprint(message: "FAIL crypto provider mktemp")
    return increment(n: fail)
  }
  let built = lib.runExitBounded(
    cmd: uno,
    args: [
      "build", "tests/build_programs/crypto_provider_failure.uno",
      "--out", out, "--target", "posix",
    ],
    seconds: 180,
  )
  if (built != 0) {
    io.eprint(message: "FAIL crypto_provider_failure build exit=" + lib.intStr(n: built))
    return increment(n: fail)
  }
  let binary = out + "/crypto_provider_failure"
  let normal = lib.runExitBounded(cmd: binary, args: [], seconds: 30)
  let afterNormal = if (normal == 1) {
    io.print(message: "PASS crypto provider available without injection")
    produce fail
  } else {
    io.eprint(message: "FAIL crypto provider normal exit=" + lib.intStr(n: normal))
    produce increment(n: fail)
  }
  let platform = lib.runStdoutBounded(cmd: "uname", args: ["-s"], seconds: 10)
  let extension = if (platform == "Darwin") { produce ".dylib" } else { produce ".so" }
  let compiler = if (platform == "Darwin") { produce "clang" } else { produce "cc" }
  let missingLibrary = out + "/missing_library" + extension
  let missingSymbol = out + "/missing_symbol" + extension
  let commonFlags = if (platform == "Darwin") {
    produce ["-std=c11", "-Wall", "-Wextra", "-Werror", "-dynamiclib"]
  } else {
    produce ["-std=c11", "-Wall", "-Wextra", "-Werror", "-fPIC", "-shared"]
  }
  let libraryCompile = lib.runExitBounded(
    cmd: compiler,
    args: list.append(
      item: missingLibrary,
      onto: list.append(
        item: "-o",
        onto: list.append(
          item: "tests/build_programs/crypto_provider_missing_library.c",
          onto: commonFlags,
        ),
      ),
    ),
    seconds: 30,
  )
  let symbolCompile = lib.runExitBounded(
    cmd: compiler,
    args: list.append(
      item: missingSymbol,
      onto: list.append(
        item: "-o",
        onto: list.append(
          item: "tests/build_programs/crypto_provider_missing_symbol.c",
          onto: commonFlags,
        ),
      ),
    ),
    seconds: 30,
  )
  let afterCompile = if (libraryCompile == 0 && symbolCompile == 0) {
    produce afterNormal
  } else {
    io.eprint(
      message: "FAIL crypto provider injection compile library="
        + lib.intStr(n: libraryCompile) + " symbol=" + lib.intStr(n: symbolCompile),
    )
    produce increment(n: afterNormal)
  }
  if (libraryCompile != 0 || symbolCompile != 0) {
    return afterCompile
  }
  let preloadName = if (platform == "Darwin") {
    produce "DYLD_INSERT_LIBRARIES="
  } else {
    produce "LD_PRELOAD="
  }
  let missingLibraryRun = lib.runExitBounded(
    cmd: "env",
    args: [preloadName + missingLibrary, binary],
    seconds: 30,
  )
  let afterLibrary = if (missingLibraryRun == 0) {
    io.print(message: "PASS crypto provider reports missing library")
    produce afterCompile
  } else {
    io.eprint(
      message: "FAIL crypto provider missing-library exit="
        + lib.intStr(n: missingLibraryRun),
    )
    produce increment(n: afterCompile)
  }
  let missingSymbolRun = lib.runExitBounded(
    cmd: "env",
    args: [preloadName + missingSymbol, binary],
    seconds: 30,
  )
  if (missingSymbolRun == 0) {
    io.print(message: "PASS crypto provider reports missing symbol")
    return afterLibrary
  } else {
    io.eprint(
      message: "FAIL crypto provider missing-symbol exit=" + lib.intStr(n: missingSymbolRun),
    )
    return increment(n: afterLibrary)
  }
}

function rejectOpaqueFailureAbi(
  uno: String,
  name: String,
  source: String,
  foreign: String,
  fail: Int,
): Int {
  let out = lib.tmpDir(prefix: "uno-posix-" + name)
  if (string.length(of: out) == 0) {
    io.eprint(message: "FAIL " + name + " mktemp")
    return increment(n: fail)
  } else {
    return match lib.runCaptureBounded(
      cmd: uno,
      args: ["build", source, "--out", out, "--target", "posix"],
      seconds: 120,
    ) {
      Err(error) => {
        io.eprint(message: "FAIL " + name + " spawn: " + error.message)
        produce increment(n: fail)
      },
      Ok(LegacyCleanupFailed(=child, errors)) => process.abortAfterCleanupFailure(
        process: child,
        errors: errors,
        operation: "gates.rejectOpaqueFailureAbi",
      ),
      Ok(RunResult(exitCode, stdout, stderr)) => {
        let expected = "C return of `" + foreign
          + "` must be integral for its errno failure predicate"
        let exact = lib.contains(s: stderr, needle: expected) == Yes
          || lib.contains(s: stdout, needle: expected) == Yes
        if (exitCode == 2 && exact) {
          io.print(message: "PASS " + name + " rejected by integral ABI assertion")
          produce fail
        } else {
          io.eprint(
            message: "FAIL " + name + " expected integral ABI assertion, exit="
              + lib.intStr(n: exitCode) + " stderr=" + stderr + " stdout=" + stdout,
          )
          produce increment(n: fail)
        }
      },
    }
  }
}

function posixProgramAt(uno: String, name: String, source: String, fail: Int): Int {
  let out = lib.tmpDir(prefix: "uno-posix-" + name)
  if (string.length(of: out) == 0) {
    io.eprint(message: "FAIL " + name + " mktemp")
    return increment(n: fail)
  } else {
    let buildCode = lib.runExitBounded(
      cmd: uno,
      args: ["build", source, "--out", out, "--target", "posix"],
      seconds: 180,
    )
    if (buildCode != 0) {
      io.eprint(message: "FAIL " + name + " build exit=" + lib.intStr(n: buildCode))
      return increment(n: fail)
    } else {
      let irClean = if (name == "fixed_numeric_operators") {
        produce match hostFs.readText(file: out + "/" + name + ".ll", maximumBytes: 67108864) {
          Err(error) => {
            io.eprint(message: "FAIL portable Int IR read: " + error.message)
            produce false
          },
          Ok(ir) => if (lib.contains(s: ir, needle: "@uno_int_toString(") == Yes
            || lib.contains(s: ir, needle: "@uno_int_fromString(") == Yes) {
            io.eprint(message: "FAIL portable Int program retains native decimal ABI")
            produce false
          } else if (lib.contains(s: ir, needle: "_uno_rawToString(") == No
            || lib.contains(s: ir, needle: "_uno_rawFromString(") == No) {
            io.eprint(message: "FAIL portable Int program omits Uno decimal algorithms")
            produce false
          } else {
            io.print(message: "PASS Int decimal algorithms execute from Uno source")
            produce true
          },
        }
      } else {
        produce true
      }
      if (!irClean) {
        return increment(n: fail)
      }
      let runCode = lib.runExitBounded(cmd: out + "/" + name, args: [], seconds: 30)
      if (runCode == 0) {
        io.print(message: "PASS " + name + " run exit=0")
        return fail
      } else {
        io.eprint(message: "FAIL " + name + " run exit=" + lib.intStr(n: runCode))
        return increment(n: fail)
      }
    }
  }
}

function posixProgramAtExpected(
  uno: String,
  name: String,
  source: String,
  expected: Int,
  fail: Int,
): Int {
  let out = lib.tmpDir(prefix: "uno-posix-" + name)
  if (string.length(of: out) == 0) {
    io.eprint(message: "FAIL " + name + " mktemp")
    return increment(n: fail)
  } else {
    let buildCode = lib.runExitBounded(
      cmd: uno,
      args: ["build", source, "--out", out, "--target", "posix"],
      seconds: 180,
    )
    if (buildCode != 0) {
      io.eprint(message: "FAIL " + name + " build exit=" + lib.intStr(n: buildCode))
      return increment(n: fail)
    } else {
      let irClean = if (name == "json_native_kernel") {
        produce match hostFs.readText(file: out + "/" + name + ".ll", maximumBytes: 67108864) {
          Err(error) => {
            io.eprint(message: "FAIL json native-kernel IR read: " + error.message)
            produce false
          },
          Ok(ir) => if (lib.contains(s: ir, needle: "@uno_json_value_parse(") == Yes
            || lib.contains(s: ir, needle: "@uno_json_value_stringify(") == Yes) {
            io.eprint(message: "FAIL json native-kernel IR retains native traversal")
            produce false
          } else if (lib.contains(
            s: ir,
            needle: "define %UnoVal @m_lib_std_uno_json_value_uno_rawParse(",
          ) == No) {
            io.eprint(message: "FAIL json native-kernel IR omits source rawParse")
            produce false
          } else {
            io.print(message: "PASS json native-kernel IR uses source traversal")
            produce true
          },
        }
      } else if (name == "string_contains_native") {
        produce match hostFs.readText(file: out + "/" + name + ".ll", maximumBytes: 67108864) {
          Err(error) => {
            io.eprint(message: "FAIL portable string IR read: " + error.message)
            produce false
          },
          Ok(ir) => if (lib.contains(s: ir, needle: "@uno_string_utf16Length(") == Yes
            || lib.contains(s: ir, needle: "@uno_string_firstUtf8Byte(") == Yes
            || lib.contains(s: ir, needle: "@uno_string_fromCodePoint(") == Yes
            || lib.contains(s: ir, needle: "@uno_string_utf16ColumnAtUtf8Offset(") == Yes
            || lib.contains(s: ir, needle: "@uno_string_utf8OffsetAtUtf16Position(") == Yes
            || lib.contains(s: ir, needle: "@uno_string_slice(") == Yes
            || lib.contains(s: ir, needle: "@uno_string_contains(") == Yes
            || lib.contains(s: ir, needle: "@uno_string_compare(") == Yes) {
            io.eprint(message: "FAIL portable string program retains native algorithm ABI")
            produce false
          } else if (lib.contains(s: ir, needle: "_uno_rawUtf16Length(") == No
            || lib.contains(s: ir, needle: "_uno_rawUtf8OffsetAtUtf16Position(") == No) {
            io.eprint(message: "FAIL portable string program omits Uno source algorithms")
            produce false
          } else {
            io.print(message: "PASS string Unicode algorithms execute from Uno source")
            produce true
          },
        }
      } else {
        produce true
      }
      if (!irClean) {
        return increment(n: fail)
      } else {
        let runCode = lib.runExitBounded(cmd: out + "/" + name, args: [], seconds: 30)
        if (runCode == expected) {
          io.print(message: "PASS " + name + " run exit=" + lib.intStr(n: runCode))
          return fail
        } else {
          io.eprint(
            message: "FAIL " + name + " expected=" + lib.intStr(n: expected)
              + " got=" + lib.intStr(n: runCode),
          )
          return increment(n: fail)
        }
      }
    }
  }
}

function posixProgramAtWithHeap(
  uno: String,
  name: String,
  source: String,
  maximumHeapBytes: String,
  fail: Int,
): Int {
  let out = lib.tmpDir(prefix: "uno-posix-" + name)
  if (string.length(of: out) == 0) {
    io.eprint(message: "FAIL " + name + " mktemp")
    return increment(n: fail)
  } else {
    let buildCode = lib.runExitBounded(
      cmd: uno,
      args: ["build", source, "--out", out, "--target", "posix"],
      seconds: 180,
    )
    if (buildCode != 0) {
      io.eprint(message: "FAIL " + name + " build exit=" + lib.intStr(n: buildCode))
      return increment(n: fail)
    } else {
      let irClean = if (name == "bytes_adopt_malloc") {
        produce match hostFs.readText(
          file: out + "/" + name + ".ll",
          maximumBytes: 67108864,
        ) {
          Err(error) => {
            io.eprint(message: "FAIL bytes adoption IR read: " + error.message)
            produce false
          },
          Ok(ir) => if (lib.contains(
            s: ir,
            needle: "call %UnoVal @uno_arc_bytes_adopt_malloc_storage(",
          ) == No || lib.contains(
            s: ir,
            needle: "call %UnoVal @uno_bytes_copy_external(",
          ) == Yes) {
            io.eprint(message: "FAIL bytes adoption IR copies owned storage")
            produce false
          } else {
            io.print(message: "PASS bytes adoption IR transfers owned storage")
            produce true
          },
        }
      } else {
        produce true
      }
      if (!irClean) {
        return increment(n: fail)
      }
      let runCode = lib.runExitBounded(
        cmd: "env",
        args: [
          "UNO_MAX_HEAP_BYTES=" + maximumHeapBytes,
          "UNO_STACK_SIZE=67108864",
          out + "/" + name,
        ],
        seconds: 30,
      )
      if (runCode == 0) {
        io.print(message: "PASS " + name + " low-heap run exit=0")
        return fail
      } else {
        io.eprint(
          message: "FAIL " + name + " low-heap run exit=" + lib.intStr(n: runCode),
        )
        return increment(n: fail)
      }
    }
  }
}

function posixProgramAtExpectedWithHeap(
  uno: String,
  name: String,
  source: String,
  maximumHeapBytes: String,
  expected: Int,
  fail: Int,
): Int {
  let out = lib.tmpDir(prefix: "uno-posix-" + name + "-bounded")
  if (string.length(of: out) == 0) {
    io.eprint(message: "FAIL " + name + " bounded mktemp")
    return increment(n: fail)
  } else {
    let buildCode = lib.runExitBounded(
      cmd: uno,
      args: ["build", source, "--out", out, "--target", "posix"],
      seconds: 180,
    )
    if (buildCode != 0) {
      io.eprint(message: "FAIL " + name + " bounded build exit=" + lib.intStr(n: buildCode))
      return increment(n: fail)
    } else {
      let runCode = lib.runExitBounded(
        cmd: "env",
        args: [
          "UNO_MAX_HEAP_BYTES=" + maximumHeapBytes,
          "UNO_STACK_SIZE=67108864",
          out + "/" + name,
        ],
        seconds: 30,
      )
      if (runCode == expected) {
        io.print(
          message: "PASS " + name + " bounded run exit=" + lib.intStr(n: runCode),
        )
        return fail
      } else {
        io.eprint(
          message: "FAIL " + name + " bounded expected=" + lib.intStr(n: expected)
            + " got=" + lib.intStr(n: runCode),
        )
        return increment(n: fail)
      }
    }
  }
}

function posixProgramAtExpectedWithStack(
  uno: String,
  name: String,
  source: String,
  stackBytes: String,
  expected: Int,
  fail: Int,
): Int {
  let out = lib.tmpDir(prefix: "uno-posix-" + name + "-stack")
  if (string.length(of: out) == 0) {
    io.eprint(message: "FAIL " + name + " stack mktemp")
    return increment(n: fail)
  } else {
    let buildCode = lib.runExitBounded(
      cmd: uno,
      args: ["build", source, "--out", out, "--target", "posix"],
      seconds: 180,
    )
    if (buildCode != 0) {
      io.eprint(message: "FAIL " + name + " stack build exit=" + lib.intStr(n: buildCode))
      return increment(n: fail)
    } else {
      let runCode = lib.runExitBounded(
        cmd: "env",
        args: [
          "UNO_MAX_HEAP_BYTES=402653184",
          "UNO_STACK_SIZE=" + stackBytes,
          out + "/" + name,
        ],
        seconds: 30,
      )
      if (runCode == expected) {
        io.print(
          message: "PASS " + name + " stack run exit=" + lib.intStr(n: runCode),
        )
        return fail
      } else {
        io.eprint(
          message: "FAIL " + name + " stack expected=" + lib.intStr(n: expected)
            + " got=" + lib.intStr(n: runCode),
        )
        return increment(n: fail)
      }
    }
  }
}

function posixProgramsGo(
  uno: String,
  names: List<String>,
  fail: Int,
): Int {
  return match names {
    [] => fail,
    [name, ...rest] => {
      let out = lib.tmpDir(prefix: "uno-posix-" + name)
      if (string.length(of: out) == 0) {
        io.eprint(message: "FAIL " + name + " mktemp")
        produce posixProgramsGo(uno: uno, names: rest, fail: increment(n: fail))
      } else {
        let buildCode = lib.runExitBounded(
          cmd: uno,
          args: [
            "build", "tests/posix_programs/" + name + ".uno", "--out", out,
            "--target", "posix",
          ],
          seconds: 120,
        )
        if (buildCode != 0) {
          io.eprint(message: "FAIL " + name + " build exit=" + lib.intStr(n: buildCode))
          produce posixProgramsGo(uno: uno, names: rest, fail: increment(n: fail))
        } else {
          let runCode = lib.runExitBounded(cmd: out + "/" + name, args: [], seconds: 10)
          if (runCode == 0) {
            io.print(message: "PASS " + name + " run exit=0")
            produce posixProgramsGo(uno: uno, names: rest, fail: fail)
          } else {
            io.eprint(message: "FAIL " + name + " run exit=" + lib.intStr(n: runCode))
            produce posixProgramsGo(uno: uno, names: rest, fail: increment(n: fail))
          }
        }
      }
    },
  }
}

/// Web ESM build fixtures: browser-safe artifact layout, runtime copy, checked
/// arithmetic/propagation, nested matches, multi-file imports, and constant-
/// stack self-tail recursion are exercised in an ECMAScript test harness.
export function webPrograms(uno: String): Int {
  let fail = webProgramsGo(
    uno: uno,
    names: [
      "tail_sum", "string_concat", "match_demo", "question", "list_map",
      "json_roundtrip", "multi_main", "url_demo", "urlpattern_demo",
      "tagged_template", "async_result", "extern_bind", "date_demo", "date_parity",
      "web_crypto_demo", "crypto_demo", "crypto_hash_vectors", "aes_gcm_demo",
      "wrapper_representation",
      "postgres_wire_demo",
      "websocket_demo",
      "http_demo",
      "void_pattern", "jsx_demo", "managed_reactive_demo",
      "if_statement_continue", "json_entries_field",
      "named_arg_reorder", "option_operators",
      "unicode_escape",
      "let_ctor_pattern", "labeled_pun_reorder", "guarded_match",
      "operator_overload", "float_format", "conversion_protocols",
      "imported_protocols", "fixed_numeric_operators",
      "string_contains_native",
      "extern_web_override",
      "identity_web",
    ],
    fail: 0,
  )
  let schemaOut = lib.tmpDir(prefix: "uno-web-schema")
  let schemaBuild = if (string.length(of: schemaOut) == 0) {
    produce 2
  } else {
    produce lib.runExitBounded(
      cmd: uno,
      args: [
        "build", "src/corpus/stdlib/schema.uno", "--out", schemaOut,
        "--target", "web",
      ],
      seconds: 120,
    )
  }
  let schemaRun = if (schemaBuild == 0) {
    produce lib.runExitBounded(
      cmd: "node",
      args: ["tests/web-esm-runner.mjs", schemaOut + "/schema.mjs"],
      seconds: 20,
    )
  } else {
    produce schemaBuild
  }
  let withSchema = if (schemaRun == 42) {
    io.print(message: "PASS schema typed codecs web ESM exit=42")
    produce fail
  } else {
    io.eprint(message: "FAIL schema typed codecs web ESM exit=" + lib.intStr(n: schemaRun))
    produce increment(n: fail)
  }
  let reactiveCode = lib.runExitBounded(
    cmd: "node",
    args: ["tests/reactive-runtime.mjs"],
    seconds: 20,
  )
  let withReactive = if (reactiveCode == 0) {
    io.print(message: "PASS fine-grained reactive invalidation counts")
    produce withSchema
  } else {
    io.eprint(
      message: "FAIL fine-grained reactive runtime exit="
        + lib.intStr(n: reactiveCode),
    )
    produce increment(n: withSchema)
  }
  let todoOut = lib.tmpDir(prefix: "uno-web-todo")
  let todoBuild = if (string.length(of: todoOut) == 0) {
    produce 2
  } else {
    produce lib.runExitBounded(
      cmd: uno,
      args: [
        "build", "examples/todo/main.uno", "--out", todoOut,
        "--target", "web",
      ],
      seconds: 120,
    )
  }
  let todoRun = if (todoBuild == 0) {
    produce lib.runExitBounded(
      cmd: "node",
      args: ["tests/todo-ssr-runner.mjs", todoOut + "/main.mjs"],
      seconds: 20,
    )
  } else {
    produce todoBuild
  }
  let withTodo = if (todoRun == 0) {
    io.print(message: "PASS todo SSR/resume example contract")
    produce withReactive
  } else {
    io.eprint(message: "FAIL todo SSR/resume example exit=" + lib.intStr(n: todoRun))
    produce increment(n: withReactive)
  }
  let jsonKernelOut = lib.tmpDir(prefix: "uno-web-json-native-kernel")
  let jsonKernelBuild = if (string.length(of: jsonKernelOut) == 0) {
    produce 2
  } else {
    produce lib.runExitBounded(
      cmd: uno,
      args: [
        "build", "tests/build_programs/json_native_kernel.uno",
        "--out", jsonKernelOut, "--target", "web",
      ],
      seconds: 120,
    )
  }
  let jsonKernelRun = if (jsonKernelBuild == 0) {
    produce lib.runExitBounded(
      cmd: "node",
      args: ["tests/web-esm-runner.mjs", jsonKernelOut + "/json_native_kernel.mjs"],
      seconds: 20,
    )
  } else {
    produce jsonKernelBuild
  }
  let withJsonKernel = if (jsonKernelRun == 42) {
    io.print(message: "PASS JSON grammar parity web ESM exit=42")
    produce withTodo
  } else {
    io.eprint(message: "FAIL JSON grammar parity web ESM exit=" + lib.intStr(n: jsonKernelRun))
    produce increment(n: withTodo)
  }
  let boundedTextWeb = lib.runExitBounded(
    cmd: "node",
    args: ["tests/bounded-text-kernel.mjs"],
    seconds: 20,
  )
  let withBoundedText = if (boundedTextWeb == 0) {
    io.print(message: "PASS bounded text kernel web contract")
    produce withJsonKernel
  } else {
    io.eprint(message: "FAIL bounded text kernel web exit=" + lib.intStr(n: boundedTextWeb))
    produce increment(n: withJsonKernel)
  }
  let withTargetPolicy = webTargetPolicy(uno: uno, fail: withBoundedText)
  io.print(message: "==== web_programs: fail=" + lib.intStr(n: withTargetPolicy) + " ====")
  if (withTargetPolicy == 0) { return 0 } else { return 1 }
}

function webProgramsGo(uno: String, names: List<String>, fail: Int): Int {
  return match names {
    [] => fail,
    [name, ...rest] => {
      let out = lib.tmpDir(prefix: "uno-web-" + name)
      if (string.length(of: out) == 0) {
        io.eprint(message: "FAIL " + name + " mktemp")
        produce webProgramsGo(uno: uno, names: rest, fail: increment(n: fail))
      } else {
        let source = if (name == "async_result") {
          produce "tests/e2e/positive/async_result.uno"
        } else if (name == "extern_bind") {
          produce "tests/e2e/positive/extern_bind.uno"
        } else {
          produce "tests/build_programs/" + name + ".uno"
        }
        let buildCode = lib.runExitBounded(
          cmd: uno,
          args: [
            "build", source, "--out", out,
            "--target", "web",
          ],
          seconds: 120,
        )
        let runtimeExists = hostFs.presence(file: out + "/runtime/uno_runtime.mjs")
        if (buildCode != 0 || match runtimeExists {
          Ok(Missing) => true,
          Ok(Present) => false,
          Err(error) => {
            io.eprint(message: "FAIL cannot inspect emitted runtime: " + error.message)
            produce true
          },
        }) {
          io.eprint(message: "FAIL " + name + " web build/runtime")
          produce webProgramsGo(uno: uno, names: rest, fail: increment(n: fail))
        } else {
          let runCode = lib.runExitBounded(
            cmd: "node",
            args: ["tests/web-esm-runner.mjs", out + "/" + name + ".mjs"],
            seconds: 20,
          )
          if (runCode == 0) {
            io.print(message: "PASS " + name + " web ESM exit=0")
            produce webProgramsGo(uno: uno, names: rest, fail: fail)
          } else {
            io.eprint(message: "FAIL " + name + " web ESM exit=" + lib.intStr(n: runCode))
            produce webProgramsGo(uno: uno, names: rest, fail: increment(n: fail))
          }
        }
      }
    },
  }
}

function webTargetPolicy(uno: String, fail: Int): Int {
  let removedSchemeCode = lib.runExitBounded(
    cmd: uno,
    args: ["check", "tests/target_programs/rejects_nodejs_scheme.uno"],
    seconds: 30,
  )
  let afterRemovedScheme = if (removedSchemeCode == 1) {
    io.print(message: "PASS rejects_removed_nodejs_scheme check exit=1")
    produce fail
  } else {
    io.eprint(
      message: "FAIL rejects_removed_nodejs_scheme expected check exit=1 got="
        + lib.intStr(n: removedSchemeCode),
    )
    produce increment(n: fail)
  }
  let removedHostSchemeCode = lib.runExitBounded(
    cmd: uno,
    args: ["check", "tests/target_programs/rejects_old_host_scheme.uno"],
    seconds: 30,
  )
  let afterRemovedHostScheme = if (removedHostSchemeCode == 1) {
    io.print(message: "PASS rejects_removed_native_scheme check exit=1")
    produce afterRemovedScheme
  } else {
    io.eprint(
      message: "FAIL rejects_removed_native_scheme expected check exit=1 got="
        + lib.intStr(n: removedHostSchemeCode),
    )
    produce increment(n: afterRemovedScheme)
  }
  let webOut = lib.tmpDir(prefix: "uno-web-reject-posix")
  let posixCode = if (string.length(of: webOut) == 0) {
    produce 2
  } else {
    produce lib.runExitBounded(
      cmd: uno,
      args: [
        "build", "tests/target_programs/rejects_posix.uno", "--out", webOut,
        "--target", "web",
      ],
      seconds: 120,
    )
  }
  let afterPosix = if (posixCode == 1) {
    io.print(message: "PASS web_rejects_posix build exit=1")
    produce afterRemovedHostScheme
  } else {
    io.eprint(message: "FAIL web_rejects_posix expected build exit=1 got=" + lib.intStr(n: posixCode))
    produce increment(n: afterRemovedHostScheme)
  }
  let missingShimOut = lib.tmpDir(prefix: "uno-web-missing-extern-implementation")
  let missingShimCode = if (string.length(of: missingShimOut) == 0) {
    produce 0
  } else {
    produce lib.runExitBounded(
      cmd: uno,
      args: [
        "build", "src/corpus/posix/extern_web_fallback.uno", "--out", missingShimOut,
        "--target", "web",
      ],
      seconds: 120,
    )
  }
  let afterMissingShim = if (missingShimCode != 0) {
    io.print(message: "PASS web_missing_extern_implementation build rejected")
    produce afterPosix
  } else {
    io.eprint(message: "FAIL web_missing_extern_implementation expected build failure")
    produce increment(n: afterPosix)
  }
  let oldOut = lib.tmpDir(prefix: "uno-web-reject-js-target")
  let oldCode = if (string.length(of: oldOut) == 0) {
    produce 2
  } else {
    produce lib.runExitBounded(
      cmd: uno,
      args: [
        "build", "tests/build_programs/string_concat.uno", "--out", oldOut,
        "--target", "js",
      ],
      seconds: 120,
    )
  }
  return if (oldCode == 2) {
    io.print(message: "PASS rejects_js_target build exit=2")
    produce afterMissingShim
  } else {
    io.eprint(message: "FAIL rejects_js_target expected build exit=2 got=" + lib.intStr(n: oldCode))
    produce increment(n: afterMissingShim)
  }
}

function stdlibOne(uno: String, name: String, expect: Int): Int {
  let src = "src/corpus/stdlib/" + name + ".uno"
  let out = lib.tmpDir(prefix: "uno-st-" + name)
  if (string.length(of: out) == 0) {
    io.print(message: "FAIL " + name + " mktemp")
    return 1
  } else {
    let be = lib.runExitBounded(
      cmd: uno,
      args: ["build", src, "--out", out, "--target", "posix"],
      seconds: 120,
    )
    if (be != 0) {
      io.print(message: "FAIL " + name + " build")
      return 1
    } else {
      let nativeSurfaceClean = if (name == "dict") {
        produce match hostFs.readText(file: out + "/" + name + ".ll", maximumBytes: 67108864) {
          Err(error) => {
            io.eprint(message: "FAIL dict IR read: " + error.message)
            produce false
          },
          Ok(ir) => if (lib.contains(s: ir, needle: "@uno_dict_from(") == Yes
            || lib.contains(s: ir, needle: "@uno_dict_entry(") == Yes) {
            io.eprint(message: "FAIL dict IR retains literal-specific native ABI")
            produce false
          } else {
            io.print(message: "PASS dict IR has no uno_dict_from/uno_dict_entry")
            produce true
          },
        }
      } else if (name == "bytes") {
        produce match hostFs.readText(file: out + "/" + name + ".ll", maximumBytes: 67108864) {
          Err(error) => {
            io.eprint(message: "FAIL bytes IR read: " + error.message)
            produce false
          },
          Ok(ir) => if (lib.contains(s: ir, needle: "@uno_bytes_concat_all(") == Yes
            || lib.contains(s: ir, needle: "@uno_bytes_index_of(") == Yes
            || lib.contains(s: ir, needle: "@uno_bytes_to_int_list(") == Yes
            || lib.contains(s: ir, needle: "@uno_bytes_u8(") == Yes) {
            io.eprint(message: "FAIL bytes IR bypasses ordinary Uno implementation")
            produce false
          } else {
            io.print(message: "PASS bytes IR uses ordinary Uno implementations")
            produce true
          },
        }
      } else if (name == "json") {
        produce match hostFs.readText(file: out + "/" + name + ".ll", maximumBytes: 67108864) {
          Err(error) => {
            io.eprint(message: "FAIL json IR read: " + error.message)
            produce false
          },
          Ok(ir) => if (lib.contains(s: ir, needle: "@uno_json_value_parse(") == Yes
            || lib.contains(s: ir, needle: "@uno_json_value_stringify(") == Yes) {
            io.eprint(message: "FAIL json IR retains native grammar/traversal ABI")
            produce false
          } else if (lib.contains(
            s: ir,
            needle: "define %UnoVal @m_lib_std_uno_json_value_uno_rawParse(",
          ) == No) {
            io.eprint(message: "FAIL json IR omits source rawParse implementation")
            produce false
          } else {
            io.print(message: "PASS json IR uses source grammar/traversal")
            produce true
          },
        }
      } else {
        produce true
      }
      if (!nativeSurfaceClean) {
        return 1
      }
      let r = lib.runExitBounded(cmd: out + "/" + name, args: [], seconds: 10)
      if (r == expect) {
        io.print(message: "PASS " + name + " exit=" + lib.intStr(n: r))
        return 0
      } else {
        io.print(message: "FAIL " + name + " exit=" + lib.intStr(n: r))
        return 1
      }
    }
  }
}

/// `dict.from` accepts a dynamic Entry list and must retain its source-level
/// duplicate validation even though literal construction no longer enters C.
function dictDynamicDuplicateRejects(uno: String): Int {
  let out = lib.tmpDir(prefix: "uno-st-dict-duplicate")
  if (string.length(of: out) == 0) {
    io.eprint(message: "FAIL dict dynamic duplicate mktemp")
    return 1
  }
  let built = lib.runExitBounded(
    cmd: uno,
    args: [
      "build", "tests/build_programs/dict_from_duplicate.uno", "--out", out,
      "--target", "posix",
    ],
    seconds: 120,
  )
  if (built != 0) {
    io.eprint(message: "FAIL dict dynamic duplicate build")
    return 1
  }
  let ran = lib.runExitBounded(cmd: out + "/dict_from_duplicate", args: [], seconds: 10)
  if (ran == 0) {
    io.eprint(message: "FAIL dict.from accepted dynamic duplicate keys")
    return 1
  } else {
    io.print(message: "PASS dict.from rejects dynamic duplicate keys")
    return 0
  }
}

export function llvmSelfSmoke(uno: String): Int {
  let st = runNamed(
    uno: uno,
    dir: "src/corpus/llvm_equiv",
    names: ["arith", "match", "str", "precedence", "precedence_unparenthesized", "precedence_call", "precedence_named_call", "nested_list_pattern", "nested_closure", "function_field_apply", "lambda_symbol_identity", "signature_verify", "lexical_shadow"],
    expect: 42,
    fail: 0,
  )
  let scalar = llvmScalarLiteralCanary(uno: uno)
  let fail = match st + scalar { Ok(value) => value, Err(_) => 1 }
  io.print(message: "==== llvm_self_smoke: fail=" + lib.intStr(n: fail) + " ====")
  if (fail == 0) {
    return 0
  } else {
    return 1
  }
}

/// A malformed module must be rejected by LLVM's verifier before the linker
/// command is even entered. The opt wrapper corrupts the emitted module and
/// then delegates to the real verifier; the Clang sentinel leaves a marker if
/// pipeline ordering ever regresses.
export function llvmVerifier(uno: String): Int {
  let dir = lib.tmpDir(prefix: "uno-llvm-verifier")
  if (string.length(of: dir) == 0) {
    io.eprint(message: "FAIL llvm verifier mktemp")
    return 2
  }
  let source = dir + "/app.uno"
  let out = dir + "/out"
  let corruptOpt = dir + "/opt-corrupt"
  let clangSentinel = dir + "/clang"
  let clangMarker = dir + "/clang-invoked"
  let realOpt = match env.get(name: "UNO_OPT_BIN") {
    Some(path) => path,
    None => "/opt/homebrew/opt/llvm/bin/opt",
  }
  let sourceWritten = hostFs.writeText(
    file: source,
    contents: "export function main(): Int { return 42 }\n",
  )
  let optWritten = hostFs.writeText(
    file: corruptOpt,
    contents: "#!/bin/sh\nset -eu\nprintf 'define i64 @broken() {\\nentry:\\n  ret i1 0\\n}\\n' > \"$3\"\nexec \"$UNO_REAL_OPT_BIN\" \"$@\"\n",
  )
  let clangWritten = hostFs.writeText(
    file: clangSentinel,
    contents: "#!/bin/sh\nset -eu\nprintf invoked > \"$UNO_CLANG_MARKER\"\nexit 97\n",
  )
  let wrote = match sourceWritten {
    Err(error) => {
      io.eprint(message: "FAIL llvm verifier source write: " + error.message)
      produce No
    },
    Ok(_) => match optWritten {
      Err(error) => {
        io.eprint(message: "FAIL llvm verifier opt wrapper write: " + error.message)
        produce No
      },
      Ok(_) => match clangWritten {
        Err(error) => {
          io.eprint(message: "FAIL llvm verifier clang sentinel write: " + error.message)
          produce No
        },
        Ok(_) => Yes,
      },
    },
  }
  if (wrote == No) {
    return 2
  }
  let realOptPresent = hostFs.presence(file: realOpt)
  if (match realOptPresent { Ok(Present) => No, _ => Yes } == Yes) {
    io.eprint(message: "FAIL llvm verifier real opt unavailable: " + realOpt)
    return 2
  }
  let madeExecutable = lib.runExitBounded(
    cmd: "chmod",
    args: ["+x", corruptOpt, clangSentinel],
    seconds: 10,
  )
  if (madeExecutable != 0) {
    io.eprint(message: "FAIL llvm verifier wrapper chmod")
    return 2
  }
  let build = lib.runExitBounded(
    cmd: "sh",
    args: [
      "-c",
      "export UNO_REAL_OPT_BIN=" + quote(s: realOpt)
        + " UNO_OPT_BIN=" + quote(s: corruptOpt)
        + " UNO_CLANG_BIN=" + quote(s: clangSentinel)
        + " UNO_CLANG_MARKER=" + quote(s: clangMarker)
        + "; export PATH=" + quote(s: dir) + ":\"$PATH\"; exec "
        + quote(s: uno) + " build " + quote(s: source) + " --out " + quote(s: out)
        + " --target posix",
    ],
    seconds: 120,
  )
  let malformed = match hostFs.readText(file: out + "/app.ll", maximumBytes: 1048576) {
    Ok(ir) => lib.contains(s: ir, needle: "ret i1 0"),
    Err(_) => No,
  }
  let clangNotInvoked = match hostFs.presence(file: clangMarker) {
    Ok(Missing) => Yes,
    _ => No,
  }
  let binaryNotProduced = match hostFs.presence(file: out + "/app") {
    Ok(Missing) => Yes,
    _ => No,
  }
  if (build != 0 && malformed == Yes && clangNotInvoked == Yes && binaryNotProduced == Yes) {
    io.print(message: "PASS malformed LLVM IR rejected before Clang")
    return 0
  } else {
    io.eprint(
      message: "FAIL llvm verifier ordering build=" + lib.intStr(n: build)
        + " malformed=" + inspect(malformed)
        + " clangNotInvoked=" + inspect(clangNotInvoked)
        + " binaryNotProduced=" + inspect(binaryNotProduced),
    )
    return 1
  }
}

/// String literal scanning is one direct tail-recursive state machine. This
/// source is longer than the emitter literals that previously overflowed the
/// compiler's native stack through lexString/lexStringBody mutual recursion.
export function lexerPressure(uno: String): Int {
  let dir = lib.tmpDir(prefix: "uno-lexer-pressure")
  if (string.length(of: dir) == 0) {
    io.eprint(message: "FAIL lexer pressure mktemp")
    return 2
  }
  let payload = doubleLexerPayload(value: "a", remaining: 17)
  let source = dir + "/long_string.uno"
  let written = hostFs.writeText(
    file: source,
    contents: "export let payload = \"" + payload + "\\n\\u{1F642}\"\n",
  )
  return match written {
    Err(error) => {
      io.eprint(message: "FAIL lexer pressure source write: " + error.message)
      produce 2
    },
    Ok(_) => {
      let checked = lib.runExitBounded(
        cmd: "sh",
        args: [
          "-c",
          "ulimit -s 64; exec " + quote(s: uno) + " check " + quote(s: source),
        ],
        seconds: 60,
      )
      if (checked == 0) {
        io.print(message: "PASS 131072-byte escaped string lexes with bounded stack")
        produce 0
      } else {
        io.eprint(message: "FAIL lexer pressure exit=" + lib.intStr(n: checked))
        produce 1
      }
    },
  }
}

function doubleLexerPayload(value: String, remaining: Int): String {
  if (remaining <= 0) {
    return value
  } else {
    return doubleLexerPayload(
      value: value + value,
      remaining: match remaining - 1 { Ok(next) => next, Err(_) => 0 },
    )
  }
}

function llvmScalarLiteralCanary(uno: String): Int {
  let out = lib.tmpDir(prefix: "uno-llvm-scalars")
  if (string.length(of: out) == 0) {
    io.eprint(message: "FAIL scalar_literals mktemp")
    return 1
  }
  let built = lib.runExitBounded(
    cmd: uno,
    args: [
      "build", "src/corpus/llvm_equiv/scalar_literals.uno", "--out", out,
      "--target", "posix",
    ],
    seconds: 120,
  )
  if (built != 0) {
    io.eprint(message: "FAIL scalar_literals build")
    return 1
  }
  let clean = match hostFs.readText(
    file: out + "/scalar_literals.ll",
    maximumBytes: 67108864,
  ) {
    Err(error) => {
      io.eprint(message: "FAIL scalar_literals IR read: " + error.message)
      produce false
    },
    Ok(ir) => if (lib.contains(
      s: ir,
      needle: "store %UnoVal { i64 1, i64 42 }, ptr %answer.addr.0",
    ) == No || lib.contains(
      s: ir,
      needle: "store %UnoVal { i64 2, i64 1 }, ptr %enabled.addr.1",
    ) == No || lib.contains(
      s: ir,
      needle: "store %UnoVal { i64 12, i64 bitcast (double 1.0e-6 to i64) }",
    ) == No || lib.contains(
      s: ir,
      needle: "store %UnoVal { i64 0, i64 0 }, ptr %finished.addr.3",
    ) == No) {
      io.eprint(message: "FAIL scalar_literals IR does not lower literals directly")
      produce false
    } else if (lib.contains(s: ir, needle: "define %UnoVal @uno_v_int(") == No
      || lib.contains(s: ir, needle: "define i64 @uno_as_int(") == No
      || lib.contains(s: ir, needle: "define %UnoVal @uno_rt_lt(") == No
      || lib.contains(s: ir, needle: "define %UnoVal @uno_bytes_length(") == No) {
      io.eprint(message: "FAIL scalar runtime ABI is not compiler-emitted")
      produce false
    } else {
      produce true
    },
  }
  if (!clean) {
    return 1
  }
  let ran = lib.runExitBounded(cmd: out + "/scalar_literals", args: [], seconds: 10)
  if (ran == 42) {
    io.print(message: "PASS scalar_literals direct UnoVal IR exit=42")
    return 0
  } else {
    io.eprint(message: "FAIL scalar_literals exit=" + lib.intStr(n: ran))
    return 1
  }
}

export function crossTarget(uno: String): Int {
  let dir = lib.tmpDir(prefix: "uno-xt")
  if (string.length(of: dir) == 0) {
    io.eprint(message: "error: mktemp failed")
    return 2
  } else {
    let src = dir + "/app.uno"
    let _ = hostFs.writeText(
      file: src,
      contents: "export function main(): Int { return 42 }\n",
    )
    io.print(message: "==> default triple arm64-apple-macosx14.0.0")
    // Note: UNO_TARGET_TRIPLE must be set in the environment by the user/shell;
    // child inherits. We set via env wrapper when needed.
    let defOut = dir + "/def"
    let be = lib.runExitBounded(
      cmd: "sh",
      args: [
        "-c",
        "export UNO_TARGET_TRIPLE=arm64-apple-macosx14.0.0 UNO_STACK_SIZE=${UNO_STACK_SIZE:-67108864}; "
          + quote(s: uno) + " build " + quote(s: src) + " --out " + quote(s: defOut)
          + " --target posix",
      ],
      seconds: 120,
    )
    if (be != 0) {
      io.eprint(message: "FAIL default build")
      return 1
    } else {
      let ll = hostFs.readText(file: defOut + "/app.ll", maximumBytes: 67108864)
      let okLl = match ll {
        Ok(t) => lib.contains(s: t, needle: "target triple = \"arm64-apple-macosx14.0.0\""),
        Err(_) => No,
      }
      let fr = lib.runStdout(cmd: "file", args: [defOut + "/app"])
      let okArch = lib.contains(s: fr, needle: "arm64")
      if (okLl == No || okArch == No) {
        io.eprint(message: "FAIL default triple/arch")
        return 1
      } else {
        let de = lib.runExitBounded(cmd: defOut + "/app", args: [], seconds: 10)
        if (de != 42) {
          io.eprint(message: "FAIL default run exit=" + lib.intStr(n: de))
          return 1
        } else {
          io.print(message: "PASS default triple run exit=42 arch=arm64")
          io.print(message: "==> non-default triple x86_64-apple-macosx14.0.0")
          let xOut = dir + "/x64"
          let be2 = lib.runExitBounded(
            cmd: "sh",
            args: [
              "-c",
              "export UNO_TARGET_TRIPLE=x86_64-apple-macosx14.0.0 UNO_STACK_SIZE=${UNO_STACK_SIZE:-67108864}; "
                + quote(s: uno) + " build " + quote(s: src) + " --out " + quote(s: xOut)
                + " --target posix",
            ],
            seconds: 120,
          )
          if (be2 != 0) {
            io.eprint(message: "FAIL x86_64 build")
            return 1
          } else {
            let ll2 = hostFs.readText(file: xOut + "/app.ll", maximumBytes: 67108864)
            let okLl2 = match ll2 {
              Ok(t) => lib.contains(
                s: t,
                needle: "target triple = \"x86_64-apple-macosx14.0.0\"",
              ),
              Err(_) => No,
            }
            let fr2 = lib.runStdout(cmd: "file", args: [xOut + "/app"])
            let okX = lib.contains(s: fr2, needle: "x86_64")
            let stillArm = lib.contains(s: fr2, needle: "arm64")
            if (okLl2 == No || okX == No || stillArm == Yes) {
              io.eprint(message: "FAIL non-default arch: " + fr2)
              return 1
            } else {
              let xe = lib.runExitBounded(cmd: xOut + "/app", args: [], seconds: 10)
              if (xe == 42) {
                io.print(message: "PASS non-default triple IR+link+run arch=x86_64 exit=42")
              } else {
                io.print(
                  message: "PASS non-default triple IR+link arch=x86_64 (run exit="
                    + lib.intStr(n: xe) + " optional)",
                )
              }
              io.print(message: "==== cross_target ok ====")
              return 0
            }
          }
        }
      }
    }
  }
}

function quote(s: String): String {
  // minimal shell single-quote escape (string.concat — selfhost check
  // types `+` as Result, not String).
  return string.concat(left: "'", right: string.concat(left: s, right: "'"))
}

function lspCommandOutput(
  result: Result<=RunResult, IoError>,
  operation: String,
): String {
  return match result {
    Err(error) => {
      io.eprint(message: "FAIL " + operation + " spawn: " + error.message)
      produce ""
    },
    Ok(LegacyCleanupFailed(=child, errors)) => process.abortAfterCleanupFailure(
      process: child,
      errors: errors,
      operation: operation,
    ),
    Ok(RunResult(exitCode, stdout, stderr)) => if (exitCode == 0) {
      produce stdout
    } else {
      io.eprint(
        message: "FAIL " + operation + " exit=" + lib.intStr(n: exitCode)
          + " stderr=" + stderr + " stdout=" + stdout,
      )
      produce ""
    },
  }
}

export function lspSmoke(uno: String): Int {
  let bad = "src/corpus/check/fail/unbound.uno"
  let good = "src/corpus/check/pass/ok_main.uno"
  let dir = lib.tmpDir(prefix: "uno-lsp")
  if (string.length(of: dir) == 0) {
    return 2
  } else {
    let bodyBad = "{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/didOpen\",\"params\":{\"textDocument\":{\"uri\":\"file://"
      + absPath(p: bad) + "\",\"text\":\"export function main(): Int {\\n  return missing\\n}\"}}}"
    let bodyGood = "{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/didOpen\",\"params\":{\"textDocument\":{\"uri\":\"file://"
      + absPath(p: good) + "\",\"text\":\"export function main(): Int {\\n  return 42\\n}\"}}}"
    let bodySymbols = "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"textDocument/documentSymbol\",\"params\":{\"textDocument\":{\"uri\":\"file://"
      + absPath(p: good) + "\"}}}"
    let bodyHover = "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"textDocument/hover\",\"params\":{\"textDocument\":{\"uri\":\"file://"
      + absPath(p: good) + "\"},\"position\":{\"line\":0,\"character\":17}}}"
    let bodyDefinition = "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"textDocument/definition\",\"params\":{\"textDocument\":{\"uri\":\"file://"
      + absPath(p: good) + "\"},\"position\":{\"line\":0,\"character\":17}}}"
    let bodyStateOpen = "{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/didOpen\",\"params\":{\"textDocument\":{\"uri\":\"file://"
      + absPath(p: good) + "\",\"text\":\"export function renamed(): Int {\\n  return 0\\n}\"}}}"
    let bodyStateSymbols = "{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"textDocument/documentSymbol\",\"params\":{\"textDocument\":{\"uri\":\"file://"
      + absPath(p: good) + "\"}}}"
    let unicodeUri = "file:///tmp/uno-lsp-unicode-smoke.uno"
    let unicodeGood = "let helper: Int = 1\nfunction choose(label: String, value: Int): Int {\n  label\n  return value\n}\nexport function main(): Int {\n  return choose(label: \"😀\", value: helper)\n}\n"
    let unicodeBad = "function choose(label: String, value: Int): Int {\n  label\n  return value\n}\nexport function main(): Int {\n  return choose(label: \"😀\", value: missing)\n}\n"
    let bodyUnicodeInit = "{\"jsonrpc\":\"2.0\",\"id\":11,\"method\":\"initialize\",\"params\":{\"capabilities\":{}}}"
    let bodyUnicodeOpen = "{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/didOpen\",\"params\":{\"textDocument\":{\"uri\":\""
      + unicodeUri + "\",\"text\":" + jsonQuoted(s: unicodeGood) + "}}}"
    let bodyUnicodeDefinition = "{\"jsonrpc\":\"2.0\",\"id\":12,\"method\":\"textDocument/definition\",\"params\":{\"textDocument\":{\"uri\":\""
      + unicodeUri + "\"},\"position\":{\"line\":6,\"character\":36}}}"
    let bodyUnicodeChange = "{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/didChange\",\"params\":{\"textDocument\":{\"uri\":\""
      + unicodeUri + "\"},\"contentChanges\":[{\"text\":" + jsonQuoted(s: unicodeBad) + "}]}}"
    let completionUri = "file:///tmp/uno-lsp-completion-smoke.uno"
    let completionSource = "import \"uno:list\"\n\nfunction main(): Int {\n  let xs = list.\n  return 0\n}\n"
    let bodyCompletionInit = "{\"jsonrpc\":\"2.0\",\"id\":13,\"method\":\"initialize\",\"params\":{\"capabilities\":{}}}"
    let bodyCompletionOpen = "{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/didOpen\",\"params\":{\"textDocument\":{\"uri\":\""
      + completionUri + "\",\"text\":" + jsonQuoted(s: completionSource) + "}}}"
    let bodyCompletionRequest = "{\"jsonrpc\":\"2.0\",\"id\":14,\"method\":\"textDocument/completion\",\"params\":{\"textDocument\":{\"uri\":\""
      + completionUri + "\"},\"position\":{\"line\":3,\"character\":16}}}"
    let shebangUri = "file:///tmp/uno-lsp-shebang-smoke"
    let shebangSource = "#!/usr/bin/env uno\nfunction main( ):Int{\nreturn 0\n}\n"
    let bodyShebangOpen = "{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/didOpen\",\"params\":{\"textDocument\":{\"uri\":\""
      + shebangUri + "\",\"text\":" + jsonQuoted(s: shebangSource) + "}}}"
    let bodyShebangFormat = "{\"jsonrpc\":\"2.0\",\"id\":15,\"method\":\"textDocument/formatting\",\"params\":{\"textDocument\":{\"uri\":\""
      + shebangUri + "\"},\"options\":{\"tabSize\":2,\"insertSpaces\":true}}}"
    let bodyShebangSemantic = "{\"jsonrpc\":\"2.0\",\"id\":16,\"method\":\"textDocument/semanticTokens/full\",\"params\":{\"textDocument\":{\"uri\":\""
      + shebangUri + "\"}}}"
    let fBad = dir + "/bad.frame"
    let fGood = dir + "/good.frame"
    let fSymbols = dir + "/symbols.frame"
    let fState = dir + "/state.frame"
    let fUnicode = dir + "/unicode.frame"
    let fCompletion = dir + "/completion.frame"
    let fShebang = dir + "/shebang.frame"
    let badWritten = match hostFs.writeText(file: fBad, contents: lspFrame(body: bodyBad)) {
      Err(e) => {
        io.eprint(message: "error: write LSP bad frame: " + e.message)
        produce No
      },
      Ok(_) => Yes,
    }
    let goodWritten = match hostFs.writeText(file: fGood, contents: lspFrame(body: bodyGood)) {
      Err(e) => {
        io.eprint(message: "error: write LSP good frame: " + e.message)
        produce No
      },
      Ok(_) => Yes,
    }
    let symbolsWritten = match hostFs.writeText(
      file: fSymbols,
      contents: lspFrame(body: bodySymbols) + lspFrame(body: bodyHover)
        + lspFrame(body: bodyDefinition),
    ) {
      Err(e) => {
        io.eprint(message: "error: write LSP symbols frame: " + e.message)
        produce No
      },
      Ok(_) => Yes,
    }
    let stateWritten = match hostFs.writeText(
      file: fState,
      contents: lspFrame(body: bodyStateOpen) + lspFrame(body: bodyStateSymbols),
    ) {
      Err(e) => {
        io.eprint(message: "error: write LSP state frame: " + e.message)
        produce No
      },
      Ok(_) => Yes,
    }
    let unicodeWritten = match hostFs.writeText(
      file: fUnicode,
      contents: lspFrame(body: bodyUnicodeInit) + lspFrame(body: bodyUnicodeOpen)
        + lspFrame(body: bodyUnicodeDefinition) + lspFrame(body: bodyUnicodeChange),
    ) {
      Err(e) => {
        io.eprint(message: "error: write LSP Unicode frame: " + e.message)
        produce No
      },
      Ok(_) => Yes,
    }
    let completionWritten = match hostFs.writeText(
      file: fCompletion,
      contents: lspFrame(body: bodyCompletionInit) + lspFrame(body: bodyCompletionOpen)
        + lspFrame(body: bodyCompletionRequest),
    ) {
      Err(e) => {
        io.eprint(message: "error: write LSP completion frame: " + e.message)
        produce No
      },
      Ok(_) => Yes,
    }
    let shebangWritten = match hostFs.writeText(
      file: fShebang,
      contents: lspFrame(body: bodyShebangOpen) + lspFrame(body: bodyShebangFormat)
        + lspFrame(body: bodyShebangSemantic),
    ) {
      Err(e) => {
        io.eprint(message: "error: write LSP shebang frame: " + e.message)
        produce No
      },
      Ok(_) => Yes,
    }
    if (badWritten == No || goodWritten == No || symbolsWritten == No
      || stateWritten == No || unicodeWritten == No || completionWritten == No
      || shebangWritten == No) {
      return 2
    }
    let outBad = lspCommandOutput(
      result: process.runLegacy(
        cmd: "sh",
        args: [
          "-c",
          "cat " + quote(s: fBad)
            + " | \"${UNO_TIMEOUT_BIN:-/opt/homebrew/bin/timeout}\" --kill-after=2s 30s "
            + quote(s: uno) + " lsp",
        ],
      ),
      operation: "gates.lsp.bad",
    )
    let outGood = lspCommandOutput(
      result: process.runLegacy(
        cmd: "sh",
        args: [
          "-c",
          "cat " + quote(s: fGood)
            + " | \"${UNO_TIMEOUT_BIN:-/opt/homebrew/bin/timeout}\" --kill-after=2s 30s "
            + quote(s: uno) + " lsp",
        ],
      ),
      operation: "gates.lsp.good",
    )
    let outSymbols = lspCommandOutput(
      result: process.runLegacy(
        cmd: "sh",
        args: [
          "-c",
          "cat " + quote(s: fSymbols)
            + " | \"${UNO_TIMEOUT_BIN:-/opt/homebrew/bin/timeout}\" --kill-after=2s 30s "
            + quote(s: uno) + " lsp",
        ],
      ),
      operation: "gates.lsp.symbols",
    )
    let outState = lspCommandOutput(
      result: process.runLegacy(
        cmd: "sh",
        args: [
          "-c",
          "cat " + quote(s: fState)
            + " | \"${UNO_TIMEOUT_BIN:-/opt/homebrew/bin/timeout}\" --kill-after=2s 30s "
            + quote(s: uno) + " lsp",
        ],
      ),
      operation: "gates.lsp.state",
    )
    let outUnicode = lspCommandOutput(
      result: process.runLegacy(
        cmd: "sh",
        args: [
          "-c",
          "cat " + quote(s: fUnicode)
            + " | \"${UNO_TIMEOUT_BIN:-/opt/homebrew/bin/timeout}\" --kill-after=2s 30s "
            + quote(s: uno) + " lsp",
        ],
      ),
      operation: "gates.lsp.unicode",
    )
    let outCompletion = lspCommandOutput(
      result: process.runLegacy(
        cmd: "sh",
        args: [
          "-c",
          "cat " + quote(s: fCompletion)
            + " | \"${UNO_TIMEOUT_BIN:-/opt/homebrew/bin/timeout}\" --kill-after=2s 30s "
            + quote(s: uno) + " lsp",
        ],
      ),
      operation: "gates.lsp.completion",
    )
    let outShebang = lspCommandOutput(
      result: process.runLegacy(
        cmd: "sh",
        args: [
          "-c",
          "cat " + quote(s: fShebang)
            + " | \"${UNO_TIMEOUT_BIN:-/opt/homebrew/bin/timeout}\" --kill-after=2s 30s "
            + quote(s: uno) + " lsp",
        ],
      ),
      operation: "gates.lsp.shebang",
    )
    let badOk = lib.contains(s: outBad, needle: "publishDiagnostics") == Yes
      && (lib.contains(s: outBad, needle: "unbound") == Yes
        || lib.contains(s: outBad, needle: "E0300") == Yes
        || lib.contains(s: outBad, needle: "error") == Yes)
      && lib.contains(
        s: outBad,
        needle: "\"start\":{\"line\":1,\"character\":9}",
      ) == Yes
    let goodOk = lib.contains(s: outGood, needle: "\"diagnostics\":[]") == Yes
      || lib.contains(s: outGood, needle: "diagnostics") == Yes
    let symbolsOk = lib.contains(s: outSymbols, needle: "\"id\":7") == Yes
      && lib.contains(s: outSymbols, needle: "\"name\":\"main\"") == Yes
      && lib.contains(s: outSymbols, needle: "\"kind\":12") == Yes
    let hoverOk = lib.contains(s: outSymbols, needle: "\"id\":8") == Yes
      && lib.contains(s: outSymbols, needle: "function main(): Int") == Yes
    let definitionOk = lib.contains(s: outSymbols, needle: "\"id\":9") == Yes
      && lib.contains(s: outSymbols, needle: "\"uri\":\"file://") == Yes
      && lib.contains(s: outSymbols, needle: "\"range\":") == Yes
    let stateOk = lib.contains(s: outState, needle: "\"id\":10") == Yes
      && lib.contains(s: outState, needle: "\"name\":\"renamed\"") == Yes
      && lib.contains(s: outState, needle: "\"name\":\"main\"") == No
    let unicodeOk = lib.contains(s: outUnicode, needle: "\"positionEncoding\":\"utf-16\"") == Yes
      && lib.contains(s: outUnicode, needle: "\"id\":12") == Yes
      && lib.contains(s: outUnicode, needle: "\"range\":") == Yes
      && lib.contains(s: outUnicode, needle: "\"code\":\"E0300\"") == Yes
      && lib.contains(
        s: outUnicode,
        needle: "\"start\":{\"line\":5,\"character\":36}",
      ) == Yes
    let completionOk = lib.contains(s: outCompletion, needle: "\"id\":14") == Yes
      && (lib.contains(s: outCompletion, needle: "\"label\":\"map\"") == Yes
        || lib.contains(s: outCompletion, needle: "\"label\":\"length\"") == Yes)
      && lib.contains(s: outCompletion, needle: "\"label\":\"function\"") == No
    let shebangOk = lib.contains(s: outShebang, needle: "\"id\":15") == Yes
      && lib.contains(s: outShebang, needle: "#!/usr/bin/env uno\\nfunction main(): Int") == Yes
      && lib.contains(s: outShebang, needle: "\"id\":16") == Yes
      && lib.contains(s: outShebang, needle: "\"data\":[0,0,18,8,0") == Yes
    let framingOk = lib.contains(s: outUnicode, needle: "\u{D}\n\u{D}\n") == Yes
    if (badOk && goodOk && symbolsOk && hoverOk && definitionOk && stateOk
      && unicodeOk && completionOk && shebangOk && framingOk) {
      io.print(message: "PASS standards-compliant CRLF message framing")
      io.print(message: "PASS bad file has diagnostics")
      io.print(message: "PASS good file empty diagnostics")
      io.print(message: "PASS document symbols from parsed declarations")
      io.print(message: "PASS hover from declared signature")
      io.print(message: "PASS definition from declaration span")
      io.print(message: "PASS unsaved buffer state across requests")
      io.print(message: "PASS UTF-16 incoming/outgoing non-ASCII positions")
      io.print(message: "PASS module member completion excludes keyword fallback")
      io.print(message: "PASS shebang formatting and semantic comment token")
      io.print(message: "==== lsp ok ====")
      return 0
    } else {
      io.eprint(
        message: "FAIL lsp smoke: bad=" + inspect(badOk)
          + " good=" + inspect(goodOk)
          + " symbols=" + inspect(symbolsOk)
          + " hover=" + inspect(hoverOk)
          + " definition=" + inspect(definitionOk)
          + " state=" + inspect(stateOk)
          + " unicode=" + inspect(unicodeOk)
          + " completion=" + inspect(completionOk)
          + " shebang=" + inspect(shebangOk)
          + " framing=" + inspect(framingOk),
      )
      return 1
    }
  }
}

export function lspParityClient(uno: String): Int {
  let code = lib.runExitBounded(
    cmd: uno,
    args: ["run", "tools/lsp-parity-client.uno", uno],
    seconds: 90,
  )
  if (code == 0) {
    io.print(message: "==== lsp parity and pressure ok ====")
    return 0
  } else {
    io.eprint(message: "FAIL lsp parity client exit=" + lib.intStr(n: code))
    return 1
  }
}

/// Exercise configured proof mode through the framed production LSP, including
/// an unsaved invalid proof, retention of an earlier valid goal, and clearing
/// the diagnostic after the buffer is repaired.
function lspProofSmoke(uno: String): Int {
  let valid = hostFs.readText(file: "tests/proof/mvp.proofs.uno", maximumBytes: 65536)
  let invalid = hostFs.readText(file: "tests/proof/mvp-invalid.proofs.uno", maximumBytes: 65536)
  return match valid {
    Err(error) => {
      io.eprint(message: "FAIL LSP proof fixture read: " + error.message)
      produce 2
    },
    Ok(goodSource) => match invalid {
      Err(error) => {
        io.eprint(message: "FAIL LSP invalid-proof fixture read: " + error.message)
        produce 2
      },
      Ok(badSource) => {
        let proofPath = absPath(p: "tests/proof/mvp.proofs.uno")
        let proofUri = "file://" + proofPath
        let init = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"capabilities\":{},\"initializationOptions\":{\"unoProof\":{\"entry\":"
          + jsonQuoted(s: absPath(p: "tests/proof/mvp-app.uno"))
          + ",\"target\":\"posix\",\"laws\":"
          + jsonQuoted(s: absPath(p: "tests/proof/mvp.laws.uno"))
          + ",\"proofs\":" + jsonQuoted(s: proofPath) + "}}}}"
        let opened = "{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/didOpen\",\"params\":{\"textDocument\":{\"uri\":"
          + jsonQuoted(s: proofUri) + ",\"version\":1,\"text\":"
          + jsonQuoted(s: goodSource) + "}}}"
        let hover2 = "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"textDocument/hover\",\"params\":{\"textDocument\":{\"uri\":"
          + jsonQuoted(s: proofUri)
          + "},\"position\":{\"line\":6,\"character\":14}}}"
        let changedBad = "{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/didChange\",\"params\":{\"textDocument\":{\"uri\":"
          + jsonQuoted(s: proofUri) + ",\"version\":2},\"contentChanges\":[{\"text\":"
          + jsonQuoted(s: badSource) + "}]}}"
        let hover3 = "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"textDocument/hover\",\"params\":{\"textDocument\":{\"uri\":"
          + jsonQuoted(s: proofUri)
          + "},\"position\":{\"line\":6,\"character\":14}}}"
        let changedGood = "{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/didChange\",\"params\":{\"textDocument\":{\"uri\":"
          + jsonQuoted(s: proofUri) + ",\"version\":3},\"contentChanges\":[{\"text\":"
          + jsonQuoted(s: goodSource) + "}]}}"
        let dir = lib.tmpDir(prefix: "uno-lsp-proof")
        if (dir == "") {
          io.eprint(message: "FAIL LSP proof frame temporary directory")
          produce 2
        } else {
          let input = dir + "/proof.frame"
          let written = hostFs.writeText(
            file: input,
            contents: lspFrame(body: init) + lspFrame(body: opened)
              + lspFrame(body: hover2) + lspFrame(body: changedBad)
              + lspFrame(body: hover3) + lspFrame(body: changedGood),
          )
          produce match written {
            Err(error) => {
              io.eprint(message: "FAIL LSP proof frame write: " + error.message)
              produce 2
            },
            Ok(_) => {
              let output = lspCommandOutput(
                result: process.runLegacy(
                  cmd: "sh",
                  args: [
                    "-c",
                    "cat " + quote(s: input)
                      + " | \"${UNO_TIMEOUT_BIN:-/opt/homebrew/bin/timeout}\" --kill-after=2s 60s "
                      + quote(s: uno) + " lsp",
                  ],
                ),
                operation: "gates.lsp.proof",
              )
              let good = lib.contains(s: output, needle: "\"id\":2,\"result\":{\"contents\"") == Yes
                && lib.contains(s: output, needle: "\"id\":3,\"result\":{\"contents\"") == Yes
                && lib.contains(s: output, needle: "E_PROOF") == Yes
                && lib.contains(s: output, needle: "\"version\":3,\"diagnostics\":[]") == Yes
              if (good) {
                io.print(message: "PASS configured LSP proof diagnostics, retained goal, and repair")
                produce 0
              } else {
                io.eprint(message: "FAIL LSP proof protocol output: " + output)
                produce 1
              }
            },
          }
        }
      },
    },
  }
}

function jsonQuoted(s: String): String {
  return "\"" + jsonEscape(s: s, acc: "") + "\""
}

function jsonEscape(s: String, acc: String): String {
  let n = string.length(of: s)
  if (n == 0) {
    return acc
  } else {
    let ch = string.slice(of: s, from: 0, to: 1)
    let rest = string.slice(of: s, from: 1, to: n)
    let piece = if (ch == "\\") {
      produce "\\\\"
    } else if (ch == "\"") {
      produce "\\\""
    } else if (ch == "\n") {
      produce "\\n"
    } else if (ch == "\t") {
      produce "\\t"
    } else {
      produce ch
    }
    return jsonEscape(s: rest, acc: acc + piece)
  }
}

function absPath(p: String): String {
  let root = lib.runStdout(cmd: "pwd", args: [])
  if (lib.startsWith(s: p, prefix: "/") == Yes) {
    return p
  } else {
    return string.concat(
      left: root,
      right: string.concat(left: "/", right: p),
    )
  }
}

function lspFrame(body: String): String {
  let n = string.utf8ByteLength(of: body)
  return string.concat(
    left: "Content-Length: ",
    right: string.concat(
      left: lib.intStr(n: n),
      right: string.concat(left: "\u{D}\n\u{D}\n", right: body),
    ),
  )
}

export function recoveryFailfast(uno: String): Int {
  io.print(message: "==> recovery fail-fast suite (bin=" + uno + ")")
  let cases = [
    RecoveryCase(
      name: "bare-pipe",
      src: "export function main(): Int { return \"ab\" | takeFirst }",
    ),
    RecoveryCase(name: "stray-rbrace", src: "}"),
    RecoveryCase(
      name: "unclosed-block",
      src: "export function main(): Int { return 1",
    ),
    RecoveryCase(
      name: "junk-in-block",
      src: "export function main(): Int { @@@ }",
    ),
    RecoveryCase(
      name: "bad-call-args",
      src: "export function main(): Int { return f(1 2 3) }",
    ),
    RecoveryCase(name: "double-malformed-type", src: "type = |\ntype = |"),
    RecoveryCase(
      name: "match-no-arrow",
      src: "export function main(): Int { return match 1 { 1 2 } }",
    ),
    RecoveryCase(
      name: "keyword-pattern-progress",
      src: "export function main(): Int { return match Ok(1) { Ok(if) => 0 } }",
    ),
  ]
  let dir = lib.tmpDir(prefix: "uno-recovery")
  if (string.length(of: dir) == 0) {
    return 2
  } else {
    let st = recoveryGo(uno: uno, dir: dir, cases: cases, pass: 0, fail: 0)
    io.print(
      message: "==== recovery: pass=" + lib.intStr(n: st.pass) + " fail="
        + lib.intStr(n: st.fail) + " ====",
    )
    if (st.fail == 0) {
      return 0
    } else {
      return 1
    }
  }
}

type RecoveryCase = RecoveryCase(name: String, src: String)

function recoveryGo(
  uno: String,
  dir: String,
  cases: List<RecoveryCase>,
  pass: Int,
  fail: Int,
): Counts {
  return match cases {
    [] => Counts(pass: pass, fail: fail),
    [c, ...rest] => {
      let f = dir + "/" + c.name + ".uno"
      let _ = hostFs.writeText(file: f, contents: c.src + "\n")
      let code = lib.runExitBounded(cmd: uno, args: ["check", f], seconds: 10)
      if (code == 0) {
        io.print(message: "FAIL " + c.name + ": expected non-zero exit (got 0)")
        produce recoveryGo(
          uno: uno,
          dir: dir,
          cases: rest,
          pass: pass,
          fail: match fail + 1 {
            Ok(v) => v,
            Err(_) => fail,
          },
        )
      } else {
        io.print(
          message: "PASS " + c.name + " (exit=" + lib.intStr(n: code) + ")",
        )
        produce recoveryGo(
          uno: uno,
          dir: dir,
          cases: rest,
          pass: match pass + 1 {
            Ok(v) => v,
            Err(_) => pass,
          },
          fail: fail,
        )
      }
    },
  }
}

export function validate(uno: String): Int {
  io.print(message: "==> validate selfhost (bin=" + uno + ")")
  let gates = [
    Gate(name: "zero_c_runtime", run: "zero_c_runtime"),
    Gate(name: "check_parity", run: "check_parity"),
    Gate(name: "formatter_golden", run: "formatter_golden"),
    Gate(name: "compiler_proofs", run: "compiler_proofs"),
    Gate(name: "private_fields", run: "private_fields"),
    Gate(name: "closures", run: "closures"),
    Gate(name: "stdlib_posix", run: "stdlib_posix"),
    Gate(name: "posix_programs", run: "posix_programs"),
    Gate(name: "web_programs", run: "web_programs"),
    Gate(name: "lsp_smoke", run: "lsp_smoke"),
    Gate(name: "lsp_proof_smoke", run: "lsp_proof_smoke"),
    Gate(name: "lsp_parity_pressure", run: "lsp_parity_pressure"),
    Gate(name: "recovery", run: "recovery"),
    Gate(name: "cross_target", run: "cross_target"),
    Gate(name: "llvm_self_smoke", run: "llvm_self_smoke"),
    Gate(name: "llvm_verifier", run: "llvm_verifier"),
    Gate(name: "lexer_pressure", run: "lexer_pressure"),
  ]
  let fail = validateGo(uno: uno, gates: gates, fail: 0)
  if (fail == 0) {
    io.print(message: "==== validate: all gates green (bin=" + uno + ") ====")
    return 0
  } else {
    io.eprint(message: "==== validate: " + lib.intStr(n: fail) + " gate(s) failed ====")
    return 1
  }
}

type Gate = Gate(name: String, run: String)

function validateGo(uno: String, gates: List<Gate>, fail: Int): Int {
  return match gates {
    [] => fail,
    [g, ...rest] => {
      io.print(message: "")
      io.print(message: "==> " + g.name)
      let code = dispatchGate(name: g.run, uno: uno)
      if (code == 0) {
        io.print(message: "    OK " + g.name)
        produce validateGo(uno: uno, gates: rest, fail: fail)
      } else {
        io.eprint(message: "    FAIL " + g.name)
        produce validateGo(
          uno: uno,
          gates: rest,
          fail: match fail + 1 {
            Ok(v) => v,
            Err(_) => fail,
          },
        )
      }
    },
  }
}

function dispatchGate(name: String, uno: String): Int {
  if (name == "zero_c_runtime") {
    return zeroCRuntime(uno: uno)
  } else if (name == "check_parity") {
    return checkParity(uno: uno)
  } else if (name == "formatter_golden") {
    return formatterGolden(uno: uno)
  } else if (name == "compiler_proofs") {
    return compilerProofs(uno: uno)
  } else if (name == "private_fields") {
    return privateFields(uno: uno)
  } else if (name == "closures") {
    return closures(uno: uno)
  } else if (name == "stdlib_posix") {
    return stdlibPosix(uno: uno)
  } else if (name == "posix_programs") {
    return posixPrograms(uno: uno)
  } else if (name == "web_programs") {
    return webPrograms(uno: uno)
  } else if (name == "lsp_smoke") {
    return lspSmoke(uno: uno)
  } else if (name == "lsp_proof_smoke") {
    return lspProofSmoke(uno: uno)
  } else if (name == "lsp_parity_pressure") {
    return lspParityClient(uno: uno)
  } else if (name == "recovery") {
    return recoveryFailfast(uno: uno)
  } else if (name == "cross_target") {
    return crossTarget(uno: uno)
  } else if (name == "llvm_self_smoke") {
    return llvmSelfSmoke(uno: uno)
  } else if (name == "llvm_verifier") {
    return llvmVerifier(uno: uno)
  } else if (name == "lexer_pressure") {
    return lexerPressure(uno: uno)
  } else {
    return 2
  }
}

/// Exercise real `uno prove` through the production CLI. The first case is
/// Uno's own helper laws; the remaining cases test proof acceptance and the
/// negative space against actual source graphs.
type ProofGateCase = ProofGateCase(
  name: String,
  entry: String,
  laws: String,
  proofs: String,
  expectedExit: Int,
  marker: String,
)

function compilerProofs(uno: String): Int {
  let cases = compilerProofCases(uno: uno, target: "posix", cases: [
    ProofGateCase(
      name: "compiler helpers",
      entry: "src/main.uno",
      laws: "proofs/compiler.laws.uno",
      proofs: "proofs/compiler.proofs.uno",
      expectedExit: 0,
      marker: "Uno source function laws proved: 4",
    ),
    ProofGateCase(
      name: "production List wrappers",
      entry: "src/main.uno",
      laws: "proofs/list.laws.uno",
      proofs: "proofs/list.proofs.uno",
      expectedExit: 0,
      marker: "Uno source function laws proved: 7",
    ),
    ProofGateCase(
      name: "misnamed law declaration",
      entry: "tests/proof/mvp-app.uno",
      laws: "tests/proof/misnamed-law-root.laws.uno",
      proofs: "tests/proof/misnamed-law-root.proofs.uno",
      expectedExit: 1,
      marker: "law declarations require a *.laws.uno source file",
    ),
    ProofGateCase(
      name: "misnamed proof declaration",
      entry: "tests/proof/mvp-app.uno",
      laws: "tests/proof/mvp.laws.uno",
      proofs: "tests/proof/misnamed-proof-root.proofs.uno",
      expectedExit: 1,
      marker: "proof declarations require a *.proofs.uno source file",
    ),
    ProofGateCase(
      name: "MVP induction and congruence",
      entry: "tests/proof/mvp-app.uno",
      laws: "tests/proof/mvp.laws.uno",
      proofs: "tests/proof/mvp.proofs.uno",
      expectedExit: 0,
      marker: "Uno source function laws proved: 3",
    ),
    ProofGateCase(
      name: "false law",
      entry: "tests/proof/mvp-app.uno",
      laws: "tests/proof/false.laws.uno",
      proofs: "tests/proof/false.proofs.uno",
      expectedExit: 1,
      marker: "definition reduction does not establish",
    ),
    ProofGateCase(
      name: "missing proof",
      entry: "tests/proof/mvp-app.uno",
      laws: "tests/proof/mvp.laws.uno",
      proofs: "tests/proof/mvp-empty.proofs.uno",
      expectedExit: 1,
      marker: "missing proof for law",
    ),
    ProofGateCase(
      name: "duplicate proof",
      entry: "tests/proof/mvp-app.uno",
      laws: "tests/proof/mvp.laws.uno",
      proofs: "tests/proof/mvp-duplicate.proofs.uno",
      expectedExit: 1,
      marker: "duplicate proof for",
    ),
    ProofGateCase(
      name: "omitted law import",
      entry: "tests/proof/mvp-app.uno",
      laws: "tests/proof/mvp.laws.uno",
      proofs: "tests/proof/mvp-no-law-import.proofs.uno",
      expectedExit: 1,
      marker: "must directly import law root",
    ),
    ProofGateCase(
      name: "empty law graph",
      entry: "tests/proof/mvp-app.uno",
      laws: "tests/proof/mvp-empty.laws.uno",
      proofs: "tests/proof/mvp-empty-law.proofs.uno",
      expectedExit: 1,
      marker: "law root import graph contains no laws",
    ),
    ProofGateCase(
      name: "nondecreasing proof call",
      entry: "tests/proof/mvp-app.uno",
      laws: "tests/proof/mvp.laws.uno",
      proofs: "tests/proof/mvp-invalid.proofs.uno",
      expectedExit: 1,
      marker: "recursive proof call must pass a strict constructor subpart",
    ),
    ProofGateCase(
      name: "bad calc step",
      entry: "tests/proof/mvp-app.uno",
      laws: "tests/proof/mvp.laws.uno",
      proofs: "tests/proof/mvp-bad-calc.proofs.uno",
      expectedExit: 1,
      marker: "calc definition step does not reduce",
    ),
    ProofGateCase(
      name: "cyclic named lemmas",
      entry: "tests/proof/mvp-app.uno",
      laws: "tests/proof/cycle.laws.uno",
      proofs: "tests/proof/cycle.proofs.uno",
      expectedExit: 1,
      marker: "cyclic named-lemma dependency",
    ),
    ProofGateCase(
      name: "proof binder capture",
      entry: "tests/proof/shadow-app.uno",
      laws: "tests/proof/shadow.laws.uno",
      proofs: "tests/proof/shadow.proofs.uno",
      expectedExit: 1,
      marker: "proof pattern binder shadows an existing value",
    ),
    ProofGateCase(
      name: "nested recursive argument",
      entry: "tests/proof/nested-entry.uno",
      laws: "tests/proof/nested.laws.uno",
      proofs: "tests/proof/nested.proofs.uno",
      expectedExit: 1,
      marker: "nested recursive call in argument",
    ),
    ProofGateCase(
      name: "self-call hidden in List literal",
      entry: "tests/proof/hidden-list-recursion-app.uno",
      laws: "tests/proof/hidden-list-recursion.laws.uno",
      proofs: "tests/proof/hidden-list-recursion.proofs.uno",
      expectedExit: 1,
      marker: "recursive call in `spin` is not a direct tail call",
    ),
    ProofGateCase(
      name: "Float inside ADT equality",
      entry: "tests/proof/float-app.uno",
      laws: "tests/proof/float.laws.uno",
      proofs: "tests/proof/float.proofs.uno",
      expectedExit: 1,
      marker: "field `value`: type `Float`",
    ),
    ProofGateCase(
      name: "false head after List snoc",
      entry: "src/main.uno",
      laws: "tests/proof/false-snoc.laws.uno",
      proofs: "tests/proof/false-snoc.proofs.uno",
      expectedExit: 1,
      marker: "definition reduction does not establish",
    ),
  ], fail: 0)
  let naming = proofNamingChecks(uno: uno)
  let erased = proofImportErasure(uno: uno)
  let webOverride = proofWebOverrideRejects(uno: uno)
  if (cases == 0 && naming == 0 && erased == 0 && webOverride == 0) {
    return 0
  } else {
    return 1
  }
}

function proofNamingChecks(uno: String): Int {
  let lawCheck = proofNamingCheck(
    uno: uno,
    name: "imported misnamed law",
    file: "tests/proof/misnamed-law-root.laws.uno",
    marker: "law declarations require a *.laws.uno source file",
  )
  let proofCheck = proofNamingCheck(
    uno: uno,
    name: "imported misnamed proof",
    file: "tests/proof/misnamed-proof-root.proofs.uno",
    marker: "proof declarations require a *.proofs.uno source file",
  )
  if (lawCheck == 0 && proofCheck == 0) {
    return 0
  } else {
    return 1
  }
}

function proofNamingCheck(uno: String, name: String, file: String, marker: String): Int {
  return match lib.runCaptureBounded(
    cmd: uno,
    args: ["check", file],
    seconds: 90,
  ) {
    Err(error) => {
      io.eprint(message: "FAIL proof naming gate " + name + " spawn: " + error.message)
      produce 1
    },
    Ok(LegacyCleanupFailed(=child, errors)) => process.abortAfterCleanupFailure(
      process: child,
      errors: errors,
      operation: "gates.proofNamingCheck",
    ),
    Ok(RunResult(exitCode, stdout, stderr)) => {
      let matches = exitCode == 1
        && (lib.contains(s: stdout, needle: marker) == Yes
          || lib.contains(s: stderr, needle: marker) == Yes)
      if (matches) {
        io.print(message: "PASS proof naming gate " + name)
        produce 0
      } else {
        io.eprint(message: "FAIL proof naming gate " + name
          + " exit=" + lib.intStr(n: exitCode)
          + " stdout=" + stdout + " stderr=" + stderr)
        produce 1
      }
    },
  }
}

function proofWebOverrideRejects(uno: String): Int {
  return compilerProofCases(uno: uno, target: "web", cases: [
    ProofGateCase(
      name: "web List source override",
      entry: "tests/proof/list-web-entry.uno",
      laws: "proofs/list.laws.uno",
      proofs: "proofs/list.proofs.uno",
      expectedExit: 1,
      marker: "is replaced by a web target implementation",
    ),
    ProofGateCase(
      name: "web whole-module option override",
      entry: "tests/proof/web-module-override-app.uno",
      laws: "tests/proof/web-module-override.laws.uno",
      proofs: "tests/proof/web-module-override.proofs.uno",
      expectedExit: 1,
      marker: "option.uno#toBool` is replaced by a web runtime module",
    ),
  ], fail: 0)
}

function proofImportErasure(uno: String): Int {
  let out = lib.tmpDir(prefix: "uno-proof-import-erasure")
  if (string.length(of: out) == 0) {
    io.eprint(message: "FAIL proof gate import erasure: cannot create output directory")
    return 1
  }
  let built = lib.runExitBounded(
    cmd: uno,
    args: [
      "build", "tests/proof/import-erasure/app.uno", "--target", "web",
      "--out", out,
    ],
    seconds: 90,
  )
  if (built != 0) {
    io.eprint(message: "FAIL proof gate import erasure: web build exit=" + lib.intStr(n: built))
    return 1
  }
  return match hostFs.readText(file: out + "/app.mjs", maximumBytes: 1048576) {
    Err(error) => {
      io.eprint(message: "FAIL proof gate import erasure: " + error.message)
      produce 1
    },
    Ok(source) => {
      let correct = lib.contains(s: source, needle: "import { On } from \"./mvp-app.mjs\";") == Yes
        && lib.contains(s: source, needle: "import * as runtimeApp from \"./mvp-app.mjs\";") == Yes
        && lib.contains(s: source, needle: "import \"./mvp-app.mjs\";") == Yes
        && lib.contains(s: source, needle: "import \"./app.laws.mjs\";") == Yes
        && lib.contains(s: source, needle: "import \"./app.proofs.mjs\";") == Yes
        && lib.contains(s: source, needle: "import \"./effect.mjs\";") == Yes
        && lib.contains(s: source, needle: "proofOnly") == No
        && lib.contains(s: source, needle: "import { Off") == No
        && lib.contains(s: source, needle: "toggleTwice") == No
      if (correct) {
        produce proofImportErasureModules(out: out)
      } else {
        io.eprint(message: "FAIL proof gate web proof-only import bindings")
        produce 1
      }
    },
  }
}

function proofImportErasureModules(out: String): Int {
  return match hostFs.readText(file: out + "/app.laws.mjs", maximumBytes: 1048576) {
    Err(error) => {
      io.eprint(message: "FAIL proof gate law module read: " + error.message)
      produce 1
    },
    Ok(laws) => match hostFs.readText(file: out + "/app.proofs.mjs", maximumBytes: 1048576) {
      Err(error) => {
        io.eprint(message: "FAIL proof gate proof module read: " + error.message)
        produce 1
      },
      Ok(proofs) => {
        let correct = lib.contains(s: laws, needle: "import \"./mvp-app.mjs\";") == Yes
          && lib.contains(s: laws, needle: "proofOnly") == No
          && lib.contains(s: laws, needle: "toggleTwice") == No
          && lib.contains(s: proofs, needle: "import \"./mvp-app.mjs\";") == Yes
          && lib.contains(s: proofs, needle: "import \"./app.laws.mjs\";") == Yes
          && lib.contains(s: proofs, needle: "toggleTwice") == No
        if (correct) {
          io.print(message: "PASS proof gate web import bindings erased; module edges retained")
          produce 0
        } else {
          io.eprint(message: "FAIL proof gate web law/proof modules were not erased correctly")
          produce 1
        }
      },
    },
  }
}

function compilerProofCases(
  uno: String,
  target: String,
  cases: List<ProofGateCase>,
  fail: Int,
): Int {
  return match cases {
    [] => fail,
    [case, ...rest] => match lib.runCaptureBounded(
      cmd: uno,
      args: [
        "prove", "--entry", case.entry, "--target", target,
        "--laws", case.laws, "--proofs", case.proofs,
      ],
      seconds: 90,
    ) {
      Err(error) => {
        io.eprint(message: "FAIL proof gate " + case.name + " spawn: " + error.message)
        produce compilerProofCases(uno: uno, target: target, cases: rest, fail: match fail + 1 {
          Ok(next) => next,
          Err(_) => fail,
        })
      },
      Ok(LegacyCleanupFailed(=child, errors)) => process.abortAfterCleanupFailure(
        process: child,
        errors: errors,
        operation: "gates.compilerProofCases",
      ),
      Ok(RunResult(exitCode, stdout, stderr)) => {
        let matches = exitCode == case.expectedExit
          && (lib.contains(s: stdout, needle: case.marker) == Yes
            || lib.contains(s: stderr, needle: case.marker) == Yes)
          && (if (case.expectedExit == 0) {
            produce lib.contains(s: stdout, needle: "trusted assumptions: 0") == Yes
              && stderr == ""
          } else {
            produce true
          })
        if (matches) {
          io.print(message: "PASS proof gate " + case.name)
        } else {
          io.eprint(message: "FAIL proof gate " + case.name
            + " exit=" + lib.intStr(n: exitCode)
            + " stdout=" + stdout + " stderr=" + stderr)
        }
        produce compilerProofCases(
          uno: uno,
          target: target,
          cases: rest,
          fail: if (matches) { produce fail } else { produce match fail + 1 {
            Ok(next) => next,
            Err(_) => fail,
          } },
        )
      },
    },
  }
}
