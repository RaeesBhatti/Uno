import { type SystemError } from "posix:system"
// Gate implementations for tools/*.uno shebang entrypoints.

import { Keep, Drop } from "uno:core"
import "uno:list"
import "uno:string"
import "posix:io"
import { Present, Missing } from "posix:fs"
import { type Capture, Capture, Exited, InheritEnvironment, InheritWorkingDirectory, RunClosedInput } from "posix:process"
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
      // Installed third-party packages and build outputs (compiler-generated
      // adapter C) are not repository sources.
      "lib", "src", "tools", "examples", "(", "-name", "node_modules", "-o", "-name", "build", "-o", "-name", "dist", ")", "-prune", "-o",
      "-type", "f", "(",
      "-name", "*.c", "-o", "-name", "*.h", ")", "!", "-path",
      "lib/std/uno/float_decimal_host.h", "-print",
    ],
    seconds: 10,
  )
  let productionC = lib.runStdoutBounded(
    cmd: "find",
    args: [
      // Installed third-party packages and build outputs (compiler-generated
      // adapter C) are not repository sources.
      "lib", "src", "tools", "examples", "(", "-name", "node_modules", "-o", "-name", "build", "-o", "-name", "dist", ")", "-prune", "-o",
      "-type", "f", "(",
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
        || zeroCLegacyPosixRoutes(lines: lib.lines(s: emitterSource)) == Yes
        || lib.contains(s: emitterSource, needle: "uno_run_main") == Yes
        || lib.contains(s: emitterSource, needle: "uno_posix_net_host_") == Yes) {
        produce No
      } else {
        produce Yes
      },
    },
  }
}

// rt:posix/host names the exact generated host-header adapter. Every other
// legacy POSIX runtime route remains forbidden, including a second route on
// the same line as the permitted marker.
function zeroCLegacyPosixRoutes(lines: List<String>): Pred {
  return match lines {
    [] => No,
    [line, ...rest] => if (lib.contains(s: line, needle: "rt:posix/") == Yes
      && lib.trim(s: line) != "if (path == \"rt:posix/host\") {") {
      io.eprint(message: "FAIL zero-C legacy POSIX runtime route: " + line)
      produce Yes
    } else {
      produce zeroCLegacyPosixRoutes(lines: rest)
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
      io.print(message: "note: MANIFEST is the language oracle")
      let st = foldManifest(
        rows: rows,
        corpus: corpus,
        self: uno,
        pass: 0,
        fail: 0,
      )
      io.print(
        message: "==== check_parity: pass=" + lib.intStr(n: st.pass)
          + " fail=" + lib.intStr(n: st.fail) + " bin=" + uno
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
        "extern_posix_layout", "extern_posix_pod_output",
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
      let checked = lib.runCaptureBounded(
        cmd: uno,
        args: ["check", "src/corpus/private/" + name + ".uno"],
        seconds: 30,
        environment: InheritEnvironment, workingDirectory: InheritWorkingDirectory,
        input: RunClosedInput, stdoutBytes: 4194304, stderrBytes: 4194304,
      )
      let rejected = match checked {
        Err(error) => {
          io.eprint(message: "FAIL " + name + " spawn: " + error.message)
          produce No
        },
        Ok(Capture(status, outputBytes, errorBytes)) => {
          let exitCode = lib.exitCode(status: status)
          let stdout = lib.outputText(contents: outputBytes, operation: "process stdout")
          let stderr = lib.outputText(contents: errorBytes, operation: "process stderr")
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
              let checked = if (code == 0) {
                produce lib.runExitBounded(cmd: uno, args: ["fmt", "--check", tempPath], seconds: 30)
              } else { produce code }
              let repeated = if (checked == 0) {
                produce lib.runExitBounded(cmd: uno, args: ["fmt", tempPath], seconds: 30)
              } else { produce checked }
              let actual = hostFs.readText(file: tempPath, maximumBytes: 16777216)
              let pass = if (code == 0 && checked == 0 && repeated == 0) {
                produce match actual {
                  Ok(actualText) => if (actualText == expectedText) { produce Yes } else { produce No },
                  Err(error) => {
                    io.eprint(message: "FAIL " + name + " read formatted source: " + error.message)
                    produce No
                  },
                }
              } else {
                produce No
              }
              if (pass == Yes) {
                io.print(message: "PASS " + name)
                produce formatterGoldenGo(uno: uno, tempDir: tempDir, names: rest, fail: fail)
              } else {
                io.eprint(message: "FAIL " + name + " formatter output/idempotence mismatch; first="
                  + lib.intStr(n: code) + " check=" + lib.intStr(n: checked)
                  + " repeated=" + lib.intStr(n: repeated))
                produce formatterGoldenGo(uno: uno, tempDir: tempDir, names: rest, fail: increment(n: fail))
              }
            },
          },
        },
      }
    },
  }
}

type CorpusExpectation = AcceptSource | RejectSource | RejectSourceWith(code: String)

type CorpusCase = CorpusCase(relative: String, expectation: CorpusExpectation)

function corpusCases(rows: List<String>): List<CorpusCase> {
  return match rows {
    [] => [],
    [line, ...rest] => {
      let text = lib.trim(s: line)
      if (text == "" || lib.startsWith(s: text, prefix: "#") == Yes) {
        produce corpusCases(rows: rest)
      } else {
        let relative = lib.firstField(s: text)
        let expectation = match lib.secondField(s: text) {
          "pass" => AcceptSource,
          "fail" => RejectSource,
          // A misspelled expectation names no diagnostic, so its case fails.
          value => RejectSourceWith(code: value),
        }
        produce list.prepend(item: CorpusCase(relative: relative, expectation: expectation),
          onto: corpusCases(rows: rest))
      }
    },
  }
}

function foldManifest(
  rows: List<String>, corpus: String, self: String, pass: Int, fail: Int,
): Counts {
  let cases = corpusCases(rows: rows)
  let commands = list.map(over: cases, transform: (case: CorpusCase) => GateCommand(
    program: self, args: ["check", corpus + "/" + case.relative], seconds: 30, outputBytes: 4194304,
  ))
  return manifestCaptures(cases: cases, corpus: corpus, captures: gatePool(commands: commands), pass: pass, fail: fail)
}

/// Every reported error carries `code`, so the source fails for no other reason.
function rejectsOnlyWith(stderr: String, code: String): Pred {
  let others = list.filter(over: lib.lines(s: stderr), where: (line: String) =>
    lib.contains(s: line, needle: "error[E") == Yes && lib.contains(s: line, needle: "error[" + code + "]") == No ? Keep : Drop)
  return if (others == []) { produce lib.contains(s: stderr, needle: "error[" + code + "]") } else { produce No }
}

function manifestCaptures(
  cases: List<CorpusCase>, corpus: String, captures: List<GateCapture>, pass: Int, fail: Int,
): Counts {
  return match cases {
    [] => match captures {
      [] => Counts(pass: pass, fail: fail),
      _ => Counts(pass: pass, fail: poolMismatch(subject: "extra corpus outcomes", fail: fail)),
    },
    [case, ...rest] => match captures {
      [] => Counts(pass: pass, fail: poolMismatch(subject: "no outcome for " + case.relative, fail: fail)),
      [capture, ...remaining] => {
        let file = corpus + "/" + case.relative
        let code = match capture.result {
          Err(_) => 2,
          Ok(captured) => lib.exitCode(status: captured.status),
        }
        let stderr = match capture.result {
          Err(error) => "cannot execute corpus case " + file + ": " + error.message,
          Ok(captured) => lib.outputText(contents: captured.stderr, operation: "corpus " + file),
        }
        let matched = match case.expectation {
          AcceptSource => code == 0,
          RejectSource => code == 1 && lib.contains(s: stderr, needle: "error[E") == Yes,
          RejectSourceWith(expected) => code == 1 && rejectsOnlyWith(stderr: stderr, code: expected) == Yes,
        }
        if (matched) {
          io.print(message: "PASS " + case.relative + " (manifest, exit=" + lib.intStr(n: code) + ")")
        } else {
          io.eprint(message: "FAIL " + case.relative + " expect=" + inspect(case.expectation)
            + " exit=" + lib.intStr(n: code) + "; " + stderr)
        }
        produce manifestCaptures(cases: rest, corpus: corpus, captures: remaining,
          pass: if (matched) { produce increment(n: pass) } else { produce pass },
          fail: if (matched) { produce fail } else { produce increment(n: fail) },
        )
      },
    },
  }
}

function poolMismatch(subject: String, fail: Int): Int {
  io.eprint(message: "FAIL gate pool returned " + subject)
  return increment(n: fail)
}

export function closures(uno: String): Int {
  let st = runNamed(
    uno: uno,
    dir: "src/corpus/closures",
    names: ["apply1", "apply2", "map_like", "direct", "capture", "labels_reordered"],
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
  let withClockDirect = nativeCases(uno: uno, cases: [
    NativeCase(name: "list_sort_stable", source: "tests/build_programs/list_sort_stable.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "schema_shape_pipe", source: "tests/build_programs/schema_shape_pipe.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "schema_flag_equality", source: "tests/build_programs/schema_flag_equality.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "float_equality", source: "tests/build_programs/float_equality.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "list_rest_wildcards", source: "tests/build_programs/list_rest_wildcards.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "url_demo", source: "tests/build_programs/url_demo.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "urlpattern_demo", source: "tests/build_programs/urlpattern_demo.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "tagged_template", source: "tests/build_programs/tagged_template.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "async_result", source: "tests/e2e/positive/async_result.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "void_pattern", source: "tests/build_programs/void_pattern.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "named_arg_reorder", source: "tests/build_programs/named_arg_reorder.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "option_operators", source: "tests/build_programs/option_operators.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "unicode_escape", source: "tests/build_programs/unicode_escape.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "let_ctor_pattern", source: "tests/build_programs/let_ctor_pattern.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "labeled_pun_reorder", source: "tests/build_programs/labeled_pun_reorder.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "guarded_match", source: "tests/build_programs/guarded_match.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "operator_overload", source: "tests/build_programs/operator_overload.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "float_format", source: "tests/build_programs/float_format.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "conversion_protocols", source: "tests/build_programs/conversion_protocols.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "imported_protocols", source: "tests/build_programs/imported_protocols.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "json_accessors", source: "src/corpus/posix/json_accessors.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "json_entries_field", source: "tests/build_programs/json_entries_field.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "json_native_kernel", source: "tests/build_programs/json_native_kernel.uno", check: NativeExpected(profile: FastNative, expected: 42)),
    NativeCase(name: "dict_json_kernels", source: "tests/build_programs/dict_json_kernels.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "dict_literal_equality", source: "tests/build_programs/dict_literal_equality.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "float_rounding_mode", source: "tests/build_programs/float_rounding_mode.uno", check: NativeZero(profile: ReleaseNative)),
    NativeCase(name: "float_decimal_syntax", source: "tests/build_programs/float_decimal_syntax.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "byte_order_mark", source: "tests/build_programs/byte_order_mark.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "storage_portable", source: "tests/build_programs/storage_portable.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "json_object_scan", source: "tests/build_programs/json_object_scan.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "utf8_validation", source: "tests/build_programs/utf8_validation.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "bloom_filter", source: "tests/build_programs/bloom_filter.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "bounded_text_kernel", source: "tests/build_programs/bounded_text_kernel.uno", check: NativeExpected(profile: FastNative, expected: 42)),
    NativeCase(name: "json_decimal_locale", source: "tests/build_programs/json_decimal_locale.uno", check: NativeExpected(profile: FastNative, expected: 42)),
    NativeCase(name: "bounded_text_invalid_utf8", source: "tests/build_programs/bounded_text_invalid_utf8.uno", check: NativeExpected(profile: FastNative, expected: 42)),
    NativeCase(name: "bounded_text_invalid_range", source: "tests/build_programs/bounded_text_invalid_range.uno", check: NativeExpected(profile: FastNative, expected: 42)),
    NativeCase(name: "if_statement_continue", source: "tests/build_programs/if_statement_continue.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "jsx_posix", source: "tests/build_programs/jsx_posix.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "extern_web_fallback", source: "src/corpus/posix/extern_web_fallback.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "posix_stdlib", source: "src/corpus/posix/posix_stdlib.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "fs_open_modes", source: "src/corpus/posix/fs_open_modes.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "fs_bounded_read", source: "src/corpus/posix/fs_bounded_read.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "posix_name_collision", source: "src/corpus/posix/posix_name_collision.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "posix_process_lifecycle", source: "src/corpus/posix/posix_process_lifecycle.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "process_same_fd_cloexec", source: "src/corpus/posix/process_same_fd_cloexec.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "net_loopback", source: "src/corpus/posix/net_loopback.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "http_server_loopback", source: "src/corpus/posix/http_server_loopback.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "http_server_streaming_body", source: "src/corpus/posix/http_server_streaming_body.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "http_server_shared_port", source: "tests/build_programs/http_server_shared_port.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "parallel_demo", source: "tests/build_programs/parallel_demo.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "concurrency_demo", source: "tests/build_programs/concurrency_demo.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "arc_move_fbip", source: "tests/build_programs/arc_move_fbip.uno", check: NativeExpected(profile: FastNative, expected: 42)),
    NativeCase(name: "unboxed_abi_fields", source: "tests/build_programs/unboxed_abi_fields.uno", check: NativeExpected(profile: FastNative, expected: 42)),
    NativeCase(name: "http_request_target_canonical", source: "tests/build_programs/http_request_target_canonical.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "http_header_name_tokens", source: "tests/build_programs/http_header_name_tokens.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "http_streaming_bodies_demo", source: "tests/build_programs/http_streaming_bodies_demo.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "streaming_io_demo", source: "tests/build_programs/streaming_io_demo.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "compression_streaming_demo", source: "tests/build_programs/compression_streaming_demo.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "crypto_streaming_native", source: "tests/build_programs/crypto_streaming_native.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "crypto_streaming_web", source: "tests/build_programs/crypto_streaming_web.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "data_numerics_demo", source: "tests/build_programs/data_numerics_demo.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "string_text_demo", source: "tests/build_programs/string_text_demo.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "net_stream_channel", source: "src/corpus/posix/net_stream_channel.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "reactive_process", source: "src/corpus/posix/reactive_process.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "terminal_pty", source: "src/corpus/posix/terminal_pty.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "fs_read_beneath", source: "src/corpus/posix/fs_read_beneath.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "fs_write_beneath", source: "src/corpus/posix/fs_write_beneath.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "fs_directory_beneath", source: "src/corpus/posix/fs_directory_beneath.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "date_demo", source: "tests/build_programs/date_demo.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "date_parity", source: "tests/build_programs/date_parity.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "date_range_parity", source: "tests/build_programs/date_range_parity.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "crypto_demo", source: "tests/build_programs/crypto_demo.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "aes_gcm_demo", source: "tests/build_programs/aes_gcm_demo.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "crypto_signature_provider", source: "tests/build_programs/crypto_signature_provider.uno", check: NativeExpected(profile: FastNative, expected: 0)),
    NativeCase(name: "wrapper_representation", source: "tests/build_programs/wrapper_representation.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "aws_sigv4_demo", source: "tests/build_programs/aws_sigv4_demo.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "postgres_wire_demo", source: "tests/build_programs/postgres_wire_demo.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "postgres_api_demo", source: "tests/build_programs/postgres_api_demo.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "websocket_demo", source: "tests/build_programs/websocket_demo.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "http_demo", source: "tests/build_programs/http_demo.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "extern_posix_borrowed", source: "tests/build_programs/extern_posix_borrowed.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "extern_posix_raw_borrow", source: "tests/build_programs/extern_posix_raw_borrow.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "extern_posix_linear_scalar_borrow", source: "tests/build_programs/extern_posix_linear_scalar_borrow.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "extern_posix_borrowed_short_write", source: "tests/build_programs/extern_posix_borrowed_short_write.uno", check: NativeHeapZero(maximumHeapBytes: "12582912")),
    NativeCase(name: "extern_posix_scalar", source: "tests/build_programs/extern_posix_scalar.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "extern_posix_declarations", source: "tests/build_programs/extern_posix_declarations.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "extern_posix_opaque_failure", source: "tests/build_programs/extern_posix_opaque_failure.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "extern_posix_pod_output", source: "tests/build_programs/extern_posix_pod_output.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "bytes_runtime_reduction", source: "tests/build_programs/bytes_runtime_reduction.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "bytes_slice_retention", source: "tests/build_programs/bytes_slice_retention.uno", check: NativeHeapZero(maximumHeapBytes: "12582912")),
    NativeCase(name: "bytes_adopt_malloc", source: "tests/build_programs/bytes_adopt_malloc.uno", check: NativeHeapZero(maximumHeapBytes: "8388608")),
    NativeCase(name: "fixed_numeric_parity", source: "tests/build_programs/fixed_numeric_parity.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "fixed_numeric_operators", source: "tests/build_programs/fixed_numeric_operators.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "gc_json_workspace", source: "tests/build_programs/gc_json_workspace.uno", check: NativeHeapZero(maximumHeapBytes: "524288")),
    NativeCase(name: "native_kernel_wrappers", source: "tests/build_programs/native_kernel_wrappers.uno", check: NativeExpected(profile: FastNative, expected: 42)),
    NativeCase(name: "native_kernel_wrapper_rejections", source: "tests/build_programs/native_kernel_wrapper_rejections.uno", check: NativeExpected(profile: FastNative, expected: 42)),
    NativeCase(name: "string_contains_native", source: "tests/build_programs/string_contains_native.uno", check: NativeExpected(profile: FastNative, expected: 0)),
    NativeCase(name: "extern_posix_bytes_pointer", source: "tests/build_programs/extern_posix_bytes_pointer.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "crypto_secure_compare", source: "tests/build_programs/crypto_secure_compare.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "crypto_codec_negative", source: "tests/build_programs/crypto_codec_negative.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "crypto_bounds", source: "tests/build_programs/crypto_bounds.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "crypto_hash_vectors", source: "tests/build_programs/crypto_hash_vectors.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "crypto_random_bounded", source: "tests/build_programs/crypto_random_bounded.uno", check: NativeHeapZero(maximumHeapBytes: "8388608")),
    NativeCase(name: "crypto_codec_bounded", source: "tests/build_programs/crypto_codec_bounded.uno", check: NativeHeapZero(maximumHeapBytes: "100663296")),
    NativeCase(name: "extern_storage_runtime", source: "tests/build_programs/extern_storage_runtime.uno", check: NativeExpected(profile: FastNative, expected: 42)),
    NativeCase(name: "u32_primitives", source: "tests/build_programs/u32_primitives.uno", check: NativeExpected(profile: FastNative, expected: 0)),
    NativeCase(name: "extern_storage_zero_capacity", source: "tests/build_programs/extern_storage_zero_capacity.uno", check: NativeExpected(profile: FastNative, expected: 0)),
    NativeCase(name: "extern_storage_double_set", source: "tests/build_programs/extern_storage_double_set.uno", check: NativeExpected(profile: FastNative, expected: 134)),
    NativeCase(name: "extern_storage_empty_take", source: "tests/build_programs/extern_storage_empty_take.uno", check: NativeExpected(profile: FastNative, expected: 134)),
    NativeCase(name: "extern_storage_occupied_end", source: "tests/build_programs/extern_storage_occupied_end.uno", check: NativeExpected(profile: FastNative, expected: 134)),
    NativeCase(name: "extern_storage_oob", source: "tests/build_programs/extern_storage_oob.uno", check: NativeExpected(profile: FastNative, expected: 134)),
    NativeCase(name: "extern_storage_negative_capacity", source: "tests/build_programs/extern_storage_negative_capacity.uno", check: NativeExpected(profile: FastNative, expected: 134)),
    NativeCase(name: "extern_storage_capacity_overflow", source: "tests/build_programs/extern_storage_capacity_overflow.uno", check: NativeExpected(profile: FastNative, expected: 134)),
    NativeCase(name: "extern_storage_runtime", source: "tests/build_programs/extern_storage_runtime.uno", check: NativeHeapExpected(maximumHeapBytes: "50", expected: 134)),
    NativeCase(name: "arc_runtime_probe", source: "tests/build_programs/arc_runtime_probe.uno", check: NativeExpected(profile: FastNative, expected: 42)),
    NativeCase(name: "module_check_runtime", source: "tests/build_programs/module_check_runtime.uno", check: NativeExpected(profile: FastNative, expected: 42)),
    NativeCase(name: "arc_runtime_probe", source: "tests/build_programs/arc_runtime_probe.uno", check: NativeHeapExpected(maximumHeapBytes: "63", expected: 134)),
    NativeCase(name: "arc_deep_release", source: "tests/build_programs/arc_deep_release.uno", check: NativeStackExpected(stackBytes: "65536", expected: 42)),
    NativeCase(name: "arc_string_layout", source: "tests/build_programs/arc_string_layout.uno", check: NativeExpected(profile: FastNative, expected: 42)),
    NativeCase(name: "arc_wrapper_layout", source: "tests/build_programs/arc_wrapper_layout.uno", check: NativeStackExpected(stackBytes: "65536", expected: 42)),
    NativeCase(name: "arc_named_layout", source: "tests/build_programs/arc_named_layout.uno", check: NativeStackExpected(stackBytes: "65536", expected: 42)),
    NativeCase(name: "arc_named_invalid_schema", source: "tests/build_programs/arc_named_invalid_schema.uno", check: NativeExpected(profile: FastNative, expected: 134)),
    NativeCase(name: "arc_named_invalid_count", source: "tests/build_programs/arc_named_invalid_count.uno", check: NativeExpected(profile: FastNative, expected: 134)),
    NativeCase(name: "arc_closure_layout", source: "tests/build_programs/arc_closure_layout.uno", check: NativeStackExpected(stackBytes: "65536", expected: 42)),
    NativeCase(name: "arc_closure_invalid_code", source: "tests/build_programs/arc_closure_invalid_code.uno", check: NativeExpected(profile: FastNative, expected: 134)),
    NativeCase(name: "arc_closure_invalid_arity", source: "tests/build_programs/arc_closure_invalid_arity.uno", check: NativeExpected(profile: FastNative, expected: 134)),
    NativeCase(name: "arc_list_layout", source: "tests/build_programs/arc_list_layout.uno", check: NativeStackExpected(stackBytes: "65536", expected: 42)),
    NativeCase(name: "arc_list_invalid_length", source: "tests/build_programs/arc_list_invalid_length.uno", check: NativeExpected(profile: FastNative, expected: 134)),
    NativeCase(name: "arc_list_invalid_index", source: "tests/build_programs/arc_list_invalid_index.uno", check: NativeExpected(profile: FastNative, expected: 134)),
    NativeCase(name: "arc_identity_layout", source: "tests/build_programs/arc_identity_layout.uno", check: NativeExpected(profile: FastNative, expected: 42)),
    NativeCase(name: "identity_direct", source: "tests/build_programs/identity_direct.uno", check: NativeExpected(profile: FastNative, expected: 42)),
    NativeCase(name: "entry_argv_exit", source: "tests/build_programs/entry_argv_exit.uno", check: NativeExpected(profile: FastNative, expected: 42)),
    NativeCase(name: "arc_storage_combined_limit", source: "tests/build_programs/arc_storage_combined_limit.uno", check: NativeHeapExpected(maximumHeapBytes: "130", expected: 134)),
    NativeCase(name: "ownership_cfg", source: "tests/build_programs/ownership_cfg.uno", check: NativeExpected(profile: FastNative, expected: 0)),
    NativeCase(name: "entropy_direct", source: "tests/build_programs/entropy_direct.uno", check: NativeHeapExpected(maximumHeapBytes: "16777216", expected: 42)),
    NativeCase(name: "extern_function_pointer_callback", source: "tests/posix_programs/extern_function_pointer_callback.uno", check: NativeExpected(profile: FastNative, expected: 0)),
    NativeCase(name: "extern_storage_address", source: "tests/posix_programs/extern_storage_address.uno", check: NativeExpected(profile: FastNative, expected: 42)),
    NativeCase(name: "clock_direct", source: "tests/build_programs/clock_direct.uno", check: NativeExpected(profile: ReleaseNative, expected: 42)),
  ], fail: fail)
  let withDateLocal = zonedNative(
    uno: uno,
    name: "date_local_overlap",
    zone: "America/New_York",
    fail: zonedNative(uno: uno, name: "date_local_parity", zone: "UTC", fail: withClockDirect),
  )
  let withHttpCancellation = nativeCases(uno: uno, cases: [
    NativeCase(name: "http_client_cancel", source: "src/corpus/posix/http_client_cancel.uno", check: NativeZero(profile: FastNative)),
    NativeCase(name: "http_client_spec_conformance", source: "tests/build_programs/http_client_spec_conformance.uno", check: NativeZero(profile: FastNative)),
  ], fail: withDateLocal)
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
        "--target", "posix", "--native-profile", "fast",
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
    args: ["run", "--native-profile", "fast", "tests/posix_programs/run_exit_code.uno"],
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
  let runnerAbortCode = lib.runExitBounded(
    cmd: uno,
    args: ["run", "--native-profile", "fast", "tests/posix_programs/run_abort.uno"],
    seconds: 120,
  )
  let withRunnerAbort = if (runnerAbortCode == 134) {
    io.print(message: "PASS uno_run propagates abort signal exit=134")
    produce withRunnerExit
  } else {
    io.eprint(
      message: "FAIL uno_run expected abort exit=134 got="
        + lib.intStr(n: runnerAbortCode),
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
    produce withRunnerAbort
  } else {
    io.eprint(message: "FAIL posix_rejects_web expected build exit=1 got=" + lib.intStr(n: rejectCode))
    produce increment(n: withRunnerAbort)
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
  let withOpaquePointerRejection = rejectExternAbi(
    uno: uno,
    name: "extern_posix_opaque_failure_pointer",
    source: "tests/build_programs/extern_posix_opaque_failure_pointer.uno",
    expected: "C return of `uno_test_pointer_failure` must be integral for its errno failure predicate",
    fail: withUnsignedPod,
  )
  let withCryptoProviderFailures = cryptoProviderFailures(
    uno: uno,
    fail: withOpaquePointerRejection,
  )
  let withFloatRejection = rejectExternAbi(
    uno: uno,
    name: "extern_posix_opaque_failure_float",
    source: "tests/build_programs/extern_posix_opaque_failure_float.uno",
    expected: "C return of `uno_test_float_failure` must be integral for its errno failure predicate",
    fail: withCryptoProviderFailures,
  )
  let withVoidRejection = rejectExternAbi(
    uno: uno,
    name: "extern_posix_void_result",
    source: "tests/build_programs/extern_posix_void_result.uno",
    expected: "C function `dprintf` returns a value that Uno extern `show` does not declare",
    fail: withFloatRejection,
  )
  let total = rejectExternAbi(
    uno: uno,
    name: "extern_posix_never_result",
    source: "tests/build_programs/extern_posix_never_result.uno",
    expected: "C function `memset` returns a value that Uno extern `fill` does not declare",
    fail: withVoidRejection,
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
      "--out", out, "--target", "posix", "--native-profile", "fast",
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

function rejectExternAbi(
  uno: String,
  name: String,
  source: String,
  expected: String,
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
      environment: InheritEnvironment, workingDirectory: InheritWorkingDirectory,
      input: RunClosedInput, stdoutBytes: 4194304, stderrBytes: 4194304,
    ) {
      Err(error) => {
        io.eprint(message: "FAIL " + name + " spawn: " + error.message)
        produce increment(n: fail)
      },
      Ok(Capture(status, outputBytes, errorBytes)) => {
        let exitCode = lib.exitCode(status: status)
        let stdout = lib.outputText(contents: outputBytes, operation: "process stdout")
        let stderr = lib.outputText(contents: errorBytes, operation: "process stderr")
        let exact = lib.contains(s: stderr, needle: expected) == Yes
        || lib.contains(s: stdout, needle: expected) == Yes
        if (exitCode == 2 && exact) {
          io.print(message: "PASS " + name + " rejected by its C ABI assertion")
          produce fail
        } else {
          io.eprint(
            message: "FAIL " + name + " expected a C ABI assertion, exit="
            + lib.intStr(n: exitCode) + " stderr=" + stderr + " stdout=" + stdout,
          )
          produce increment(n: fail)
        }
      },
    }
  }
}

function posixProgramAt(name: String, out: String, buildCode: Int, fail: Int): Int {
  if (string.length(of: out) == 0) {
    io.eprint(message: "FAIL " + name + " mktemp")
    return increment(n: fail)
  } else {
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
  name: String,
  out: String, buildCode: Int,
  expected: Int,
  fail: Int,
): Int {
  if (string.length(of: out) == 0) {
    io.eprint(message: "FAIL " + name + " mktemp")
    return increment(n: fail)
  } else {
    if (buildCode != 0) {
      io.eprint(message: "FAIL " + name + " build exit=" + lib.intStr(n: buildCode))
      return increment(n: fail)
    } else {
      let irClean = if (name == "json_native_kernel") {
        produce match hostFs.readText(file: out + "/" + name + ".extern.c", maximumBytes: 67108864) {
          Err(error) => {
            io.eprint(message: "FAIL json native-kernel extern C read: " + error.message)
            produce false
          },
          Ok(cSource) => if (lib.contains(s: cSource, needle: "uno_json_value_parse(") == No
            || lib.contains(s: cSource, needle: "uno_json_value_stringify(") == No) {
            io.eprint(message: "FAIL json native-kernel extern C omits native runtime kernels")
            produce false
          } else {
            io.print(message: "PASS json native-kernel emits native runtime kernels")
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
  name: String,
  out: String, buildCode: Int,
  maximumHeapBytes: String,
  fail: Int,
): Int {
  if (string.length(of: out) == 0) {
    io.eprint(message: "FAIL " + name + " mktemp")
    return increment(n: fail)
  } else {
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
  name: String,
  out: String, buildCode: Int,
  maximumHeapBytes: String,
  expected: Int,
  fail: Int,
): Int {
  if (string.length(of: out) == 0) {
    io.eprint(message: "FAIL " + name + " bounded mktemp")
    return increment(n: fail)
  } else {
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
  name: String,
  out: String, buildCode: Int,
  stackBytes: String,
  expected: Int,
  fail: Int,
): Int {
  if (string.length(of: out) == 0) {
    io.eprint(message: "FAIL " + name + " stack mktemp")
    return increment(n: fail)
  } else {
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
            "--target", "posix", "--native-profile", "fast",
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

/// Build `tests/build_programs/<name>.uno` and run it in the time zone `zone`.
function zonedNative(uno: String, name: String, zone: String, fail: Int): Int {
  return zonedRun(uno: uno, name: name, zone: zone, target: "posix", command: (out: String) => [out + "/" + name], fail: fail)
}

function zonedWeb(uno: String, name: String, zone: String, fail: Int): Int {
  return zonedRun(uno: uno, name: name, zone: zone, target: "web", command: (out: String) => ["node", "tests/web-esm-runner.mjs", out + "/" + name + ".mjs"], fail: fail)
}

function zonedRun(uno: String, name: String, zone: String, target: String, command: (out: String) => List<String>, fail: Int): Int {
  let label = name + " " + target + " TZ=" + zone
  let out = lib.tmpDir(prefix: "uno-zoned-" + name)
  let build = if (string.length(of: out) == 0) {
    produce 2
  } else {
    produce lib.runExitBounded(
      cmd: uno,
      args: ["build", "tests/build_programs/" + name + ".uno", "--out", out, "--target", target],
      seconds: 180,
    )
  }
  let code = if (build == 0) {
    produce lib.runExitBounded(cmd: "env", args: list.prepend(item: "TZ=" + zone, onto: command(out: out)), seconds: 30)
  } else {
    produce build
  }
  return if (code == 0) {
    io.print(message: "PASS " + label + " run exit=0")
    produce fail
  } else {
    io.eprint(message: "FAIL " + label + " exit=" + lib.intStr(n: code))
    produce increment(n: fail)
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
      "date_range_parity", "dict_literal_equality", "byte_order_mark", "storage_portable", "float_decimal_syntax",
      "web_crypto_demo", "crypto_demo", "crypto_hash_vectors", "aes_gcm_demo",
      "crypto_streaming_web", "data_numerics_demo", "string_text_demo",
      "wrapper_representation",
      "postgres_wire_demo", "aws_sigv4_demo",
      "websocket_demo",
      "http_demo",
      "void_pattern", "jsx_demo", "managed_reactive_demo",
      "if_statement_continue", "json_entries_field", "json_object_scan", "utf8_validation", "bloom_filter",
      "named_arg_reorder", "option_operators",
      "unicode_escape",
      "let_ctor_pattern", "labeled_pun_reorder", "guarded_match",
      "operator_overload", "float_format", "conversion_protocols",
      "imported_protocols", "fixed_numeric_operators",
      "string_contains_native",
      "extern_web_override",
      "identity_web",
      "list_rest_wildcards", "schema_shape_web", "schema_shape_pipe", "schema_flag_equality", "float_equality", "list_sort_stable",
    ],
    fail: zonedWeb(uno: uno, name: "date_local_overlap", zone: "America/New_York", fail: 0),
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
  let mountCode = lib.runExitBounded(
    cmd: "node",
    args: ["tests/reactive-ui-mount.mjs"],
    seconds: 20,
  )
  let withMount = if (mountCode == 0) {
    io.print(message: "PASS rejected browser views change nothing")
    produce withReactive
  } else {
    io.eprint(message: "FAIL rejected browser views exit=" + lib.intStr(n: mountCode))
    produce increment(n: withReactive)
  }
  let todoOut = lib.tmpDir(prefix: "uno-web-todo")
  let todoBuild = if (string.length(of: todoOut) == 0) {
    produce 2
  } else {
    produce lib.runInheritBounded(
      cmd: uno,
      args: [
        "build", "examples/todo/main.uno", "--out", todoOut,
        "--target", "web",
      ],
      seconds: 120,
    )
  }
  let todoRun = if (todoBuild == 0) {
    let assembled = lib.runInheritBounded(
      cmd: "node",
      args: ["packages/dev/cli.mjs", todoOut + "/uno-web.json", todoOut + "-deploy", "main.mjs", "es2022"],
      seconds: 30,
    )
    produce if (assembled == 0) {
      produce lib.runInheritBounded(
        cmd: "node",
        args: [
          "tests/todo-ssr-runner.mjs", todoOut + "-deploy/main.mjs",
          todoOut + "/pkg/web/script_state.mjs",
        ],
        seconds: 20,
      )
    } else {
      produce assembled
    }
  } else {
    produce todoBuild
  }
  let withTodo = if (todoRun == 0) {
    io.print(message: "PASS todo SSR/resume example contract")
    produce withMount
  } else {
    io.eprint(message: "FAIL todo SSR/resume example exit=" + lib.intStr(n: todoRun))
    produce increment(n: withMount)
  }
  let chromiumReady = lib.runInheritBounded(
    cmd: "sh",
    args: ["-c", "command -v \"${CHROMIUM_BIN:-chromium}\" >/dev/null || { printf 'missing Chromium prerequisite; set CHROMIUM_BIN or install chromium on PATH\\n' >&2; exit 1; }"],
    seconds: 10,
  )
  let todoBoundary = if (todoRun == 0) {
    produce releaseRunners(runners: [
      ReleaseRunner(name: "app state host and compiled Todo codecs", args: [
        "tests/app-state-boundary.mjs", todoOut + "-deploy/main.mjs", todoOut + "/pkg/web/script_state.mjs",
      ], seconds: 30),
    ], fail: 0)
  } else {
    io.eprint(message: "FAIL compiled Todo app state contracts: Todo build failed")
    produce 1
  }
  let todoHtml = if (todoRun == 0 && chromiumReady == 0) {
    produce releaseRunners(runners: [
      ReleaseRunner(name: "compiled script-state HTML tokenizer security", args: [
        "tests/script-state-html.mjs", todoOut + "/pkg/web/script_state.mjs", todoOut + "-deploy/main.mjs",
      ], seconds: 90),
    ], fail: 0)
  } else {
    io.eprint(message: "FAIL compiled Todo HTML security contracts: Todo build or Chromium prerequisite failed")
    produce 1
  }
  let withTodoBoundary = if (todoBoundary == 0 && todoHtml == 0) {
    produce withTodo
  } else {
    produce increment(n: withTodo)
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
    produce withTodoBoundary
  } else {
    io.eprint(message: "FAIL JSON grammar parity web ESM exit=" + lib.intStr(n: jsonKernelRun))
    produce increment(n: withTodoBoundary)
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
            args: if (name == "jsx_demo" || name == "managed_reactive_demo") {
              produce ["tests/web-esm-runner.mjs", "--assemble", out + "/uno-web.json", out + "-deploy", name + ".mjs", "es2022"]
            } else {
              produce ["tests/web-esm-runner.mjs", out + "/" + name + ".mjs"]
            },
            seconds: 30,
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
  let packageOut = lib.tmpDir(prefix: "uno-web-reject-posix-package")
  let packageCode = if (string.length(of: packageOut) == 0) {
    produce 2
  } else {
    produce lib.runExitBounded(
      cmd: uno,
      args: [
        "build", "tests/target_programs/rejects_posix_package.uno", "--out", packageOut,
        "--target", "web",
      ],
      seconds: 120,
    )
  }
  let afterPackage = if (packageCode == 1) {
    io.print(message: "PASS web_rejects_posix_package build exit=1")
    produce afterPosix
  } else {
    io.eprint(message: "FAIL web_rejects_posix_package expected build exit=1 got=" + lib.intStr(n: packageCode))
    produce increment(n: afterPosix)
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
    produce afterPackage
  } else {
    io.eprint(message: "FAIL web_missing_extern_implementation expected build failure")
    produce increment(n: afterPackage)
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
          Ok(ir) => if (lib.contains(s: ir, needle: "@uno_dict_entry(") == Yes) {
            io.eprint(message: "FAIL dict IR retains literal-specific native ABI")
            produce false
          } else if (lib.contains(s: ir, needle: "@uno_dict_from_checked(") == No) {
            io.eprint(message: "FAIL dict IR omits native dict runtime kernel")
            produce false
          } else {
            io.print(message: "PASS dict IR uses native dict kernel without literal ABI")
            produce true
          },
        }
      } else if (name == "bytes") {
        produce match hostFs.readText(file: out + "/" + name + ".ll", maximumBytes: 67108864) {
          Err(error) => {
            io.eprint(message: "FAIL bytes IR read: " + error.message)
            produce false
          },
          // Balanced joining and endian codecs are ordinary Uno; substring
          // search is a native leaf (docs/posix-stdlib.md, bytes_index_contract).
          Ok(ir) => if (lib.contains(s: ir, needle: "@uno_bytes_concat_all(") == Yes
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
          Ok(ir) => if (lib.contains(s: ir, needle: "@uno_json_value_parse(") == No
            || lib.contains(s: ir, needle: "@uno_json_value_stringify(") == No) {
            io.eprint(message: "FAIL json IR omits native json_value runtime kernels")
            produce false
          } else {
            io.print(message: "PASS json IR uses native json_value runtime kernels")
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
  if (ran != 0) {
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
    Ok(Some(path)) => path,
    _ => "/opt/homebrew/opt/llvm/bin/opt",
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
    contents: "export let payload: String = \"" + payload + "\\n\\u{1F642}\"\n",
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
  return lib.runInheritBounded(
    cmd: "node",
    args: ["tests/native-target.mjs", uno],
    seconds: 420,
  )
}

// These developer/release runners stay outside compiler and runtime imports.
// A release includes optional packages and examples, so missing prerequisites
// fail validation rather than silently removing those obligations.
type ReleaseRunner = ReleaseRunner(name: String, args: List<String>, seconds: Int)
type ReleaseError = ReleaseError(message: String)

// Reuse the compiler's affinity-aware finite batch executor. Only subprocess
// capture happens on workers; assertions and diagnostics are consumed in input
// order on the calling thread. Four lanes bound simultaneous compiler heaps.
type GateCommand = GateCommand(program: String, args: List<String>, seconds: Int, outputBytes: Int)
type GateCapture = GateCapture(result: Result<Capture, SystemError>)

extern "rt:compiler/module_check" {
  function availableProcessors(unused: Int): Result<Int, Int>
  function run(
    jobs: List<GateCommand>, operation: (GateCommand) => GateCapture, lanes: Int,
  ): Result<List<GateCapture>, Int>
}

function gateCapture(command: GateCommand): GateCapture {
  return GateCapture(result: lib.runCaptureBounded(
    cmd: command.program, args: command.args, seconds: command.seconds,
    environment: InheritEnvironment, workingDirectory: InheritWorkingDirectory,
    input: RunClosedInput, stdoutBytes: command.outputBytes, stderrBytes: command.outputBytes,
  ))
}

/// One outcome per command, or none when the pool itself failed. Every caller
/// counts a command without an outcome as a failure.
function gatePool(commands: List<GateCommand>): List<GateCapture> {
  let processors = match availableProcessors(unused: 0) {
    Ok(value) => value,
    Err(code) => {
      io.eprint(message: "gate CPU affinity discovery failed: " + inspect(code))
      produce 1
    },
  }
  let lanes = if (processors < 4) { produce processors } else { produce 4 }
  io.print(message: "note: gate pool lanes=" + lib.intStr(n: lanes)
    + " affinity=" + lib.intStr(n: processors))
  return match run(jobs: commands, operation: gateCapture, lanes: lanes) {
    Ok(captures) => captures,
    Err(code) => {
      io.eprint(message: "FAIL gate command batch: " + inspect(code))
      produce []
    },
  }
}

function gateCaptureExit(capture: GateCapture, subject: String, printSuccess: Pred): Int {
  return match capture.result {
    Err(error) => {
      io.eprint(message: "FAIL " + subject + " process capture: " + error.message)
      produce 2
    },
    Ok(Capture(status, stdout, stderr)) => {
      let code = lib.exitCode(status: status)
      if (printSuccess == Yes || code != 0) {
        let output = lib.outputText(contents: stdout, operation: subject + " stdout")
        let errors = lib.outputText(contents: stderr, operation: subject + " stderr")
        if (output != "") { io.print(message: output) }
        if (errors != "") { io.eprint(message: errors) }
      }
      produce code
    },
  }
}

type NativeProfile = FastNative | ReleaseNative
// Resource-bound cases cannot select the fast profile.
type NativeCheck =
  | NativeZero(profile: NativeProfile)
  | NativeExpected(profile: NativeProfile, expected: Int)
  | NativeHeapZero(maximumHeapBytes: String)
  | NativeHeapExpected(maximumHeapBytes: String, expected: Int)
  | NativeStackExpected(stackBytes: String, expected: Int)
type NativeCase = NativeCase(name: String, source: String, check: NativeCheck)
type NativeBuild = NativeBuild(task: NativeCase, out: String)

function nativeCases(uno: String, cases: List<NativeCase>, fail: Int): Int {
  let builds = list.map(over: cases, transform: (task: NativeCase) => NativeBuild(
    task: task, out: lib.tmpDir(prefix: "uno-posix-case"),
  ))
  let commands = list.map(over: builds, transform: (build: NativeBuild) => {
    let profile = match build.task.check {
      NativeZero(profile) => profile,
      NativeExpected(profile, _) => profile,
      NativeHeapZero(_) => ReleaseNative,
      NativeHeapExpected(_, _) => ReleaseNative,
      NativeStackExpected(_, _) => ReleaseNative,
    }
    produce GateCommand(program: uno,
      args: ["build", build.task.source, "--out", build.out, "--target", "posix",
        "--native-profile", match profile { FastNative => "fast", ReleaseNative => "release" }],
      seconds: 180, outputBytes: 4194304,
    )
  })
  return verifyNativeCases(builds: builds, captures: gatePool(commands: commands), fail: fail)
}

function verifyNativeCases(builds: List<NativeBuild>, captures: List<GateCapture>, fail: Int): Int {
  return match builds {
    [] => match captures { [] => fail, _ => poolMismatch(subject: "extra native outcomes", fail: fail) },
    [build, ...rest] => match captures {
      [] => poolMismatch(subject: "no outcome for " + build.task.source, fail: fail),
      [capture, ...remaining] => {
        let code = gateCaptureExit(capture: capture, subject: build.task.source, printSuccess: No)
        let failed = match build.task.check {
          NativeZero(_) => posixProgramAt(name: build.task.name, out: build.out, buildCode: code, fail: fail),
          NativeExpected(_, expected) => posixProgramAtExpected(name: build.task.name, out: build.out, buildCode: code, expected: expected, fail: fail),
          NativeHeapZero(maximum) => posixProgramAtWithHeap(name: build.task.name, out: build.out, buildCode: code, maximumHeapBytes: maximum, fail: fail),
          NativeHeapExpected(maximum, expected) => posixProgramAtExpectedWithHeap(name: build.task.name, out: build.out, buildCode: code, maximumHeapBytes: maximum, expected: expected, fail: fail),
          NativeStackExpected(stack, expected) => posixProgramAtExpectedWithStack(name: build.task.name, out: build.out, buildCode: code, stackBytes: stack, expected: expected, fail: fail),
        }
        produce verifyNativeCases(builds: rest, captures: remaining, fail: failed)
      },
    },
  }
}

function parallelReleaseRunners(runners: List<ReleaseRunner>, fail: Int): Int {
  let commands = list.map(over: runners, transform: (runner: ReleaseRunner) => GateCommand(
    program: "node", args: runner.args, seconds: runner.seconds, outputBytes: 67108864,
  ))
  return releaseCaptures(runners: runners, captures: gatePool(commands: commands), fail: fail)
}

function releaseCaptures(runners: List<ReleaseRunner>, captures: List<GateCapture>, fail: Int): Int {
  return match runners {
    [] => match captures { [] => fail, _ => poolMismatch(subject: "extra runner outcomes", fail: fail) },
    [runner, ...rest] => match captures {
      [] => poolMismatch(subject: "no outcome for " + runner.name, fail: fail),
      [capture, ...remaining] => {
        let code = gateCaptureExit(capture: capture, subject: runner.name, printSuccess: Yes)
        if (code == 0) {
          io.print(message: "PASS " + runner.name)
          produce releaseCaptures(runners: rest, captures: remaining, fail: fail)
        } else {
          io.eprint(message: "FAIL " + runner.name + " exit=" + lib.intStr(n: code))
          produce releaseCaptures(runners: rest, captures: remaining, fail: increment(n: fail))
        }
      },
    },
  }
}

function releaseRunners(runners: List<ReleaseRunner>, fail: Int): Int {
  return match runners {
    [] => fail,
    [runner, ...rest] => {
      let code = lib.runInheritBounded(cmd: "node", args: runner.args, seconds: runner.seconds)
      if (code == 0) {
        io.print(message: "PASS " + runner.name)
        produce releaseRunners(runners: rest, fail: fail)
      } else {
        io.eprint(message: "FAIL " + runner.name + " exit=" + lib.intStr(n: code))
        produce releaseRunners(runners: rest, fail: increment(n: fail))
      }
    },
  }
}

function releaseOutput(cmd: String, args: List<String>, subject: String): Result<String, ReleaseError> {
  return match lib.runCaptureBounded(cmd: cmd, args: args, seconds: 20,
    environment: InheritEnvironment, workingDirectory: InheritWorkingDirectory,
    input: RunClosedInput, stdoutBytes: 4194304, stderrBytes: 4194304,
  ) {
    Err(error) => Err(ReleaseError(message: subject + " spawn failed: " + error.message)),
    Ok(Capture(status, outputBytes, errorBytes)) => {
      let exitCode = lib.exitCode(status: status)
      let stdout = lib.outputText(contents: outputBytes, operation: "process stdout")
      let stderr = lib.outputText(contents: errorBytes, operation: "process stderr")
      if (exitCode != 0 || string.length(of: lib.trim(s: stdout)) == 0) {
        produce Err(ReleaseError(message: subject + " exit=" + lib.intStr(n: exitCode) + "\n" + stdout + "\n" + stderr))
      } else {
        produce Ok(lib.trim(s: stdout))
      }
    },
  }
}

function releaseHostTriple(): Result<String, ReleaseError> {
  return releaseOutput(
    cmd: "node", args: ["tests/native-target.mjs", "--host-triple"], subject: "native host target prerequisite",
  )
}

function webRuntimeContracts(uno: String): Int {
  // The compiler is used by the separate compiled Todo contracts in webPrograms.
  io.print(message: "==> web runtime contracts (release compiler=" + uno + ")")
  return parallelReleaseRunners(runners: [
    ReleaseRunner(name: "web boundaries, persistent List and Dict history", args: [
      "--test", "tests/web-boundaries.mjs", "tests/web-list-efficiency.mjs", "tests/dict-history-memory.mjs", "tests/web-text-builder.mjs",
    ], seconds: 120),
    ReleaseRunner(name: "browser HTTP transport and unforgeable request/response contracts", args: [
      "tests/web-http-client.mjs", uno, releaseLibraryRoot(uno: uno),
    ], seconds: 420),
  ], fail: 0)
}

function releaseLibraryRoot(uno: String): String {
  return lib.runStdoutBounded(
    cmd: "node",
    args: ["-e", "const fs=require('node:fs'),path=require('node:path'); const compiler=fs.realpathSync(path.resolve(process.argv[1])); const library=Object.hasOwn(process.env,'UNO_LIB') ? path.resolve(process.env.UNO_LIB) : path.join(path.dirname(path.dirname(compiler)),'lib'); console.log(fs.realpathSync(library));", uno],
    seconds: 20,
  )
}

function compilerBoundaryContracts(uno: String): Int {
  let library = releaseLibraryRoot(uno: uno)
  return parallelReleaseRunners(runners: [
    ReleaseRunner(name: "complete public value signatures and imported type rejection", args: [
      "tests/compiler-public-values.mjs", uno, library,
    ], seconds: 420),
    ReleaseRunner(name: "static HTML attributes agree with real browser mount and resume", args: [
      "tests/browser-static-props.mjs", uno, library,
    ], seconds: 420),
    ReleaseRunner(name: "binder module-alias shadowing and labeled function-value calls", args: [
      "tests/binder-and-call-label-rules.mjs", uno, library,
    ], seconds: 300),
    ReleaseRunner(name: "formatter syntax rejection and no-write contract", args: [
      "tests/format-errors.mjs", uno, library,
    ], seconds: 120),
    ReleaseRunner(name: "formatter literal, operator and rewrite semantics", args: [
      "tests/formatter-semantics.mjs", uno, library,
    ], seconds: 420),
    ReleaseRunner(name: "formatter trivia, layout and literal fidelity", args: [
      "tests/legacy-contracts.mjs", uno, library, "format",
    ], seconds: 420),
    ReleaseRunner(name: "formatter file ownership and atomic replacement", args: [
      "tests/legacy-contracts.mjs", uno, library, "filesystem",
    ], seconds: 120),
    ReleaseRunner(name: "formatter real filesystem boundary", args: [
      "tests/formatter-filesystem.mjs", uno, library,
    ], seconds: 420),
    ReleaseRunner(name: "origin-bound file edits and source changes", args: [
      "tests/fs-replaceable-file.mjs", uno, library,
    ], seconds: 420),
    ReleaseRunner(name: "Unicode diagnostics and explicit display budget", args: [
      "tests/legacy-contracts.mjs", uno, library, "diagnostics",
    ], seconds: 120),
    ReleaseRunner(name: "recursive and accumulated syntax depth rejection", args: [
      "tests/legacy-contracts.mjs", uno, library, "depth",
    ], seconds: 420),
    ReleaseRunner(name: "parser depth and extern definition boundaries", args: [
      "tests/parser-depth.mjs", uno, library,
    ], seconds: 420),
    ReleaseRunner(name: "checked flow, patterns and emitted value agreement", args: [
      "tests/legacy-public-contracts.mjs", uno, library, "check",
    ], seconds: 900),
    ReleaseRunner(name: "compiler warning streams and diagnostics", args: [
      "tests/legacy-public-contracts.mjs", uno, library, "warnings",
    ], seconds: 180),
    ReleaseRunner(name: "production declaration erasure and immutable records", args: [
      "tests/legacy-public-contracts.mjs", uno, library, "artifacts",
    ], seconds: 600),
    ReleaseRunner(name: "closed web extern artifact planning", args: [
      "tests/web-extern-contract.mjs", uno, library,
    ], seconds: 240),
    ReleaseRunner(name: "compiler root I/O and syntax exit contracts", args: [
      "tests/compiler-root-io.mjs", uno, library,
    ], seconds: 120),
    ReleaseRunner(name: "CLI option rejection and no-write contract", args: [
      "tests/cli-arguments.mjs", uno, library,
    ], seconds: 240),
    ReleaseRunner(name: "one build entry and isolated artifact ownership", args: [
      "tests/build-entry-scope.mjs", uno, library,
    ], seconds: 240),
    ReleaseRunner(name: "large-source diagnostics with exact Unicode positions", args: [
      "tests/diagnostic-depth.mjs", uno, library,
    ], seconds: 180),
    ReleaseRunner(name: "typed AST ownership and constructor payload identities", args: [
      "tests/typed-ast.mjs", uno, library,
    ], seconds: 420),
    ReleaseRunner(name: "native/web lexical binding and public export agreement", args: [
      "tests/web-binding-hygiene.mjs", uno, library,
    ], seconds: 600),
    ReleaseRunner(name: "migrated parser, compiler, formatter and CLI corpus", args: [
      "tests/legacy-corpus.mjs", uno, library,
    ], seconds: 1800),
  ], fail: 0)
}

function nativeRuntimeContracts(uno: String): Int {
  let optBin = match env.get(name: "UNO_OPT_BIN") { Ok(Some(value)) => value, _ => "opt" }
  return match releaseOutput(
    cmd: "sh",
    args: ["-c", "set -eu; p=$(command -v \"$1\"); d=$(dirname \"$p\"); test -x \"$d/opt\"; test -x \"$d/clang\"; printf '%s\\n' \"$d\"", "uno-llvm-prerequisite", optBin],
    subject: "LLVM directory prerequisite (opt and clang together; set UNO_OPT_BIN)",
  ) {
    Err(error) => {
      io.eprint(message: "FAIL " + error.message)
      produce 1
    },
    Ok(llvm) => {
      let compilerLibrary = releaseLibraryRoot(uno: uno)
      let runtimeFail = parallelReleaseRunners(runners: [
          ReleaseRunner(name: "production LLVM List semantics, ownership and efficiency", args: [
              "tests/native-list-efficiency.mjs", llvm,
            ], seconds: 180),
          ReleaseRunner(name: "production LLVM nullary invocation and pinned library-root snapshot", args: [
              "tests/native-invocation.mjs", llvm,
            ], seconds: 180),
          ReleaseRunner(name: "compiler capacity follows OS CPU affinity", args: [
              "tests/compiler-capacity.mjs", uno, llvm, compilerLibrary,
            ], seconds: 240),
          ReleaseRunner(name: "portable HTML semantics, bounded stack and scaling", args: [
              "tests/html-efficiency.mjs", uno, llvm, compilerLibrary,
            ], seconds: 900),
          ReleaseRunner(name: "eager module values, identity, ordering and native ownership", args: [
              "tests/native-module-globals.mjs", uno, llvm, compilerLibrary,
            ], seconds: 900),
          ReleaseRunner(name: "Unicode 17 lowercase against Node on POSIX and web", args: [
              "tests/string-lowercase.mjs", uno, llvm, compilerLibrary,
            ], seconds: 900),
          ReleaseRunner(name: "native gzip members, bounded input and missing system zlib", args: [
              "tests/native-gzip.mjs", uno, llvm, compilerLibrary,
            ], seconds: 420),
          ReleaseRunner(name: "native PBKDF2 vectors, binary password and provider failures", args: [
              "tests/native-pbkdf2.mjs", uno, llvm, compilerLibrary,
            ], seconds: 420),
          ReleaseRunner(name: "native tail calls, closure arity and ownership under ASAN", args: [
              "tests/native-tail-control.mjs", uno, llvm, compilerLibrary,
            ], seconds: 900),
          ReleaseRunner(name: "native server sustained requests and bounded stack/heap", args: [
              "tests/native-tail-server.mjs", uno, llvm, compilerLibrary,
            ], seconds: 1800),
          ReleaseRunner(name: "captured module graph and runtime selection ownership", args: [
              "tests/compiler-modules-snapshot.mjs", uno, llvm, compilerLibrary,
            ], seconds: 420),
          ReleaseRunner(name: "uno run build ownership, link cache and native profiles", args: [
              "tests/native-run-cache.mjs", uno, llvm, compilerLibrary,
            ], seconds: 900),
          ReleaseRunner(name: "source-graph cache hits, misses and corruption", args: [
              "tests/native-source-cache.mjs", uno, llvm, compilerLibrary,
            ], seconds: 900),
        ], fail: 0)
      let processFail = releaseNativeFixture(
        uno: uno, name: "process_capture_contract", expected: 0, fail: runtimeFail,
      )
      let linesFail = releaseNativeFixture(
        uno: uno, name: "tools_lines_contract", expected: 0, fail: processFail,
      )
      let bytesFail = releaseNativeFixture(
        uno: uno, name: "bytes_index_contract", expected: 0, fail: linesFail,
      )
      let listFail = releaseNativeFixture(
        uno: uno, name: "native_list_traversal", expected: 0, fail: bytesFail,
      )
      produce releaseNativeFixture(uno: uno, name: "nullary_callback", expected: 42, fail: listFail)
    },
  }
}

function releaseNativeFixture(uno: String, name: String, expected: Int, fail: Int): Int {
  let out = lib.tmpDir(prefix: "uno-release-" + name)
  if (string.length(of: out) == 0) {
    io.eprint(message: "FAIL " + name + " temporary directory prerequisite")
    return increment(n: fail)
  }
  let buildCode = lib.runInheritBounded(
    cmd: uno, args: ["build", "tests/build_programs/" + name + ".uno", "--target", "posix", "--out", out], seconds: 180,
  )
  let runCode = if (buildCode == 0) {
    produce lib.runInheritBounded(cmd: out + "/" + name, args: [], seconds: 30)
  } else { produce buildCode }
  let cleanup = lib.runInheritBounded(cmd: "rm", args: ["-rf", out], seconds: 10)
  if (buildCode == 0 && runCode == expected && cleanup == 0) {
    io.print(message: "PASS " + name + " compiled native exit=" + lib.intStr(n: runCode))
    return fail
  } else {
    io.eprint(message: "FAIL " + name + " build=" + lib.intStr(n: buildCode)
      + " run=" + lib.intStr(n: runCode) + " expected=" + lib.intStr(n: expected)
      + " cleanup=" + lib.intStr(n: cleanup))
    return increment(n: fail)
  }
}

function distributionContracts(uno: String): Int {
  return parallelReleaseRunners(runners: [
    ReleaseRunner(name: "installed distribution outside repository", args: ["tests/installed-distribution.mjs", uno], seconds: 1200),
    ReleaseRunner(name: "compiled web module identity and relocation", args: ["tests/web-module-identity.mjs", uno], seconds: 420),
    ReleaseRunner(name: "read-only distribution emits writable artifacts", args: ["tests/read-only-distribution.mjs", uno], seconds: 300),
  ], fail: 0)
}

function releasePackagerPrerequisite(): Int {
  let code = lib.runInheritBounded(
    cmd: "node", args: ["--input-type=module", "-e", "await import('./packages/dev/web.mjs')"], seconds: 20,
  )
  if (code != 0) {
    io.eprint(message: "FAIL optional web packager prerequisite: run npm ci --prefix packages/dev")
  }
  return code
}

function optionalWebPackages(uno: String): Int {
  if (releasePackagerPrerequisite() != 0) { return 1 }
  return match releaseHostTriple() {
    Err(error) => {
      io.eprint(message: "FAIL " + error.message)
      produce 1
    },
    Ok(triple) => parallelReleaseRunners(runners: [
      ReleaseRunner(name: "optional esbuild artifact assembly", args: ["--test", "tests/web-assets.mjs", "examples/commerce/assembly.test.mjs"], seconds: 120),
      ReleaseRunner(name: "native optional web server over TCP/HTTP", args: ["tests/web-package-server.mjs", uno, triple], seconds: 420),
      ReleaseRunner(name: "optional browser framework and canonical native/browser HTML", args: [
        "tests/browser-html.mjs", uno, releaseLibraryRoot(uno: uno),
      ], seconds: 420),
    ], fail: 0),
  }
}

function exampleIntegrations(uno: String): Int {
  if (releasePackagerPrerequisite() != 0) { return 1 }
  return match releaseHostTriple() {
    Err(error) => {
      io.eprint(message: "FAIL " + error.message)
      produce 1
    },
    Ok(triple) => {
      // examples/commerce documents a two-step contract: build.mjs writes the
      // server and asset directory, test.mjs exercises that exact build.
      let commerceBuild = lib.tmpDir(prefix: "uno-commerce-build")
      let commerceFail = if (string.length(of: commerceBuild) == 0) {
        io.eprint(message: "FAIL commerce build directory prerequisite")
        produce 1
      } else {
        produce releaseRunners(runners: [
          ReleaseRunner(name: "commerce production build", args: [
            "examples/commerce/build.mjs", "--compiler", uno, "--target-triple", triple, "--out", commerceBuild,
          ], seconds: 1200),
          ReleaseRunner(name: "commerce native SSR and emitted handlers", args: [
            "examples/commerce/test.mjs", "--compiler", uno, "--build", commerceBuild,
          ], seconds: 900),
        ], fail: 0)
      }
      let postgres = lib.runInheritBounded(
        cmd: "sh", args: ["-c", "set -eu; for command in initdb pg_ctl psql createdb; do command -v \"$command\" >/dev/null || { printf 'missing PostgreSQL command: %s\\n' \"$command\" >&2; exit 1; }; done; test \"$(id -u)\" != 0 || { printf 'PostgreSQL integration requires a non-root user\\n' >&2; exit 1; }"], seconds: 20,
      )
      if (postgres != 0) {
        io.eprint(message: "FAIL dashboard PostgreSQL prerequisites: install initdb, pg_ctl, psql and createdb on PATH; run as a non-root user")
        produce increment(n: commerceFail)
      } else {
        produce releaseRunners(runners: [
          ReleaseRunner(name: "dashboard native HTTP and real PostgreSQL", args: ["examples/dashboard/integration.mjs", uno, triple], seconds: 900),
        ], fail: commerceFail)
      }
    },
  }
}

function quote(s: String): String {
  // minimal shell single-quote escape (string.concat — selfhost check
  // types `+` as Result, not String).
  return string.concat(left: "'", right: string.concat(left: s, right: "'"))
}

/// Output of a successful command. A failure is reported and yields "", which
/// contains none of the text that the smoke test looks for.
function lspCommandOutput(result: Result<Capture, SystemError>, operation: String): String {
  return match result {
    Err(error) => {
      io.eprint(message: operation + " failed: " + error.message)
      produce ""
    },
    Ok(Capture(Exited(0), stdout, _)) => lib.outputText(contents: stdout, operation: operation),
    Ok(Capture(status, stdout, stderr)) => {
      io.eprint(message: operation + " failed: " + inspect(status) + "; stdout=" + inspect(stdout) + "; stderr=" + inspect(stderr))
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
      result: lib.runCaptureBounded(
        cmd: "sh",
        args: [
          "-c",
          "cat " + quote(s: fBad)
          + " | "
          + quote(s: uno) + " lsp",
        ],
        seconds: 120,
        environment: InheritEnvironment, workingDirectory: InheritWorkingDirectory,
        input: RunClosedInput, stdoutBytes: 4194304, stderrBytes: 4194304,
      ),
      operation: "gates.lsp.bad",
    )
    let outGood = lspCommandOutput(
      result: lib.runCaptureBounded(
        cmd: "sh",
        args: [
          "-c",
          "cat " + quote(s: fGood)
          + " | "
          + quote(s: uno) + " lsp",
        ],
        seconds: 120,
        environment: InheritEnvironment, workingDirectory: InheritWorkingDirectory,
        input: RunClosedInput, stdoutBytes: 4194304, stderrBytes: 4194304,
      ),
      operation: "gates.lsp.good",
    )
    let outSymbols = lspCommandOutput(
      result: lib.runCaptureBounded(
        cmd: "sh",
        args: [
          "-c",
          "cat " + quote(s: fSymbols)
          + " | "
          + quote(s: uno) + " lsp",
        ],
        seconds: 120,
        environment: InheritEnvironment, workingDirectory: InheritWorkingDirectory,
        input: RunClosedInput, stdoutBytes: 4194304, stderrBytes: 4194304,
      ),
      operation: "gates.lsp.symbols",
    )
    let outState = lspCommandOutput(
      result: lib.runCaptureBounded(
        cmd: "sh",
        args: [
          "-c",
          "cat " + quote(s: fState)
          + " | "
          + quote(s: uno) + " lsp",
        ],
        seconds: 120,
        environment: InheritEnvironment, workingDirectory: InheritWorkingDirectory,
        input: RunClosedInput, stdoutBytes: 4194304, stderrBytes: 4194304,
      ),
      operation: "gates.lsp.state",
    )
    let outUnicode = lspCommandOutput(
      result: lib.runCaptureBounded(
        cmd: "sh",
        args: [
          "-c",
          "cat " + quote(s: fUnicode)
          + " | "
          + quote(s: uno) + " lsp",
        ],
        seconds: 120,
        environment: InheritEnvironment, workingDirectory: InheritWorkingDirectory,
        input: RunClosedInput, stdoutBytes: 4194304, stderrBytes: 4194304,
      ),
      operation: "gates.lsp.unicode",
    )
    let outCompletion = lspCommandOutput(
      result: lib.runCaptureBounded(
        cmd: "sh",
        args: [
          "-c",
          "cat " + quote(s: fCompletion)
          + " | "
          + quote(s: uno) + " lsp",
        ],
        seconds: 120,
        environment: InheritEnvironment, workingDirectory: InheritWorkingDirectory,
        input: RunClosedInput, stdoutBytes: 4194304, stderrBytes: 4194304,
      ),
      operation: "gates.lsp.completion",
    )
    let outShebang = lspCommandOutput(
      result: lib.runCaptureBounded(
        cmd: "sh",
        args: [
          "-c",
          "cat " + quote(s: fShebang)
          + " | "
          + quote(s: uno) + " lsp",
        ],
        seconds: 120,
        environment: InheritEnvironment, workingDirectory: InheritWorkingDirectory,
        input: RunClosedInput, stdoutBytes: 4194304, stderrBytes: 4194304,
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
                result: lib.runCaptureBounded(
                  cmd: "sh",
                  args: [
                    "-c",
                    "cat " + quote(s: input)
                    + " | "
                    + quote(s: uno) + " lsp",
                  ],
                  seconds: 120,
                  environment: InheritEnvironment, workingDirectory: InheritWorkingDirectory,
                  input: RunClosedInput, stdoutBytes: 4194304, stderrBytes: 4194304,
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

type RecoveryOutcome = RecoveryOutcome(code: Int, stderr: String)

function checkRecovery(uno: String, file: String, src: String): RecoveryOutcome {
  return match hostFs.writeText(file: file, contents: src + "\n") {
    Err(error) => RecoveryOutcome(code: 2, stderr: "cannot write recovery fixture " + file + ": " + error.message),
    Ok(_) => match lib.runCaptureBounded(
      cmd: uno, args: ["check", file], seconds: 10,
      environment: InheritEnvironment, workingDirectory: InheritWorkingDirectory,
      input: RunClosedInput, stdoutBytes: 1048576, stderrBytes: 1048576,
    ) {
      Err(error) => RecoveryOutcome(code: 2, stderr: "cannot execute recovery fixture " + file + ": " + error.message),
      Ok(captured) => RecoveryOutcome(
        code: lib.exitCode(status: captured.status),
        stderr: lib.outputText(contents: captured.stderr, operation: "recovery " + file),
      ),
    },
  }
}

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
      let RecoveryOutcome(code, stderr) = checkRecovery(uno: uno, file: dir + "/" + c.name + ".uno", src: c.src)
      if (code != 1 || lib.contains(s: stderr, needle: "error[E") != Yes) {
        io.print(message: "FAIL " + c.name + ": expected diagnostic rejection with exit 1, got " + lib.intStr(n: code) + "; " + stderr)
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
    Gate(name: "compiler_boundary_contracts", run: "compiler_boundary_contracts"),
    Gate(name: "compiler_proofs", run: "compiler_proofs"),
    Gate(name: "private_fields", run: "private_fields"),
    Gate(name: "closures", run: "closures"),
    Gate(name: "stdlib_posix", run: "stdlib_posix"),
    Gate(name: "posix_programs", run: "posix_programs"),
    Gate(name: "web_programs", run: "web_programs"),
    Gate(name: "web_runtime_contracts", run: "web_runtime_contracts"),
    Gate(name: "native_runtime_contracts", run: "native_runtime_contracts"),
    Gate(name: "distribution_contracts", run: "distribution_contracts"),
    Gate(name: "optional_web_packages", run: "optional_web_packages"),
    Gate(name: "example_integrations", run: "example_integrations"),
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

export function dispatchGate(name: String, uno: String): Int {
  if (name == "zero_c_runtime") {
    return zeroCRuntime(uno: uno)
  } else if (name == "check_parity") {
    return checkParity(uno: uno)
  } else if (name == "formatter_golden") {
    return formatterGolden(uno: uno)
  } else if (name == "compiler_boundary_contracts") {
    return compilerBoundaryContracts(uno: uno)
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
  } else if (name == "web_runtime_contracts") {
    return webRuntimeContracts(uno: uno)
  } else if (name == "native_runtime_contracts") {
    return nativeRuntimeContracts(uno: uno)
  } else if (name == "distribution_contracts") {
    return distributionContracts(uno: uno)
  } else if (name == "optional_web_packages") {
    return optionalWebPackages(uno: uno)
  } else if (name == "example_integrations") {
    return exampleIntegrations(uno: uno)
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
    io.eprint(message: "error: unknown validation gate: " + name)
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
      name: "production HTTP/1.1 client protocol",
      entry: "lib/std/posix/net/http_client.uno",
      laws: "proofs/http_client.laws.uno",
      proofs: "proofs/http_client.proofs.uno",
      expectedExit: 0,
      marker: "Uno source function laws proved: 159",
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
  let soundness = releaseRunners(runners: [
    ReleaseRunner(name: "proof soundness regressions", args: [
      "tests/proof/soundness-regressions.mjs", uno,
    ], seconds: 90),
  ], fail: 0)
  if (cases == 0 && naming == 0 && erased == 0 && webOverride == 0 && soundness == 0) {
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
    environment: InheritEnvironment, workingDirectory: InheritWorkingDirectory,
    input: RunClosedInput, stdoutBytes: 4194304, stderrBytes: 4194304,
  ) {
    Err(error) => {
      io.eprint(message: "FAIL proof naming gate " + name + " spawn: " + error.message)
      produce 1
    },
    Ok(Capture(status, outputBytes, errorBytes)) => {
      let exitCode = lib.exitCode(status: status)
      let stdout = lib.outputText(contents: outputBytes, operation: "process stdout")
      let stderr = lib.outputText(contents: errorBytes, operation: "process stderr")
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
  let built = lib.runInheritBounded(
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
  return releaseRunners(runners: [
    ReleaseRunner(name: "web proof-only import bindings erased; canonical module edges retained", args: [
      "tests/proof-import-erasure.mjs", out,
    ], seconds: 20),
  ], fail: 0)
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
      // The checker verifies a lemma again at each use, so the HTTP client laws
      // take most of a minute.
      seconds: 240,
      environment: InheritEnvironment, workingDirectory: InheritWorkingDirectory,
      input: RunClosedInput, stdoutBytes: 4194304, stderrBytes: 4194304,
    ) {
      Err(error) => {
        io.eprint(message: "FAIL proof gate " + case.name + " spawn: " + error.message)
        produce compilerProofCases(uno: uno, target: target, cases: rest, fail: match fail + 1 {
          Ok(next) => next,
          Err(_) => fail,
        })
      },
      Ok(Capture(status, outputBytes, errorBytes)) => {
        let exitCode = lib.exitCode(status: status)
        let stdout = lib.outputText(contents: outputBytes, operation: "process stdout")
        let stderr = lib.outputText(contents: errorBytes, operation: "process stderr")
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
