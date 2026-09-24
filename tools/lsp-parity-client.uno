#!/usr/bin/env -S ./bin/uno run
// Black-box LSP parity and pressure gate, implemented in Uno.
// The server is bounded independently from this client so a transport or
// analysis regression cannot freeze the validation host.

import "uno:int"
import "uno:json_value" as json
import "uno:dict" as dict
import {
  type Value,
  JsonArray,
  JsonInt,
  JsonObject,
  JsonString,
} from "uno:json_value"
import "uno:list"
import "uno:string"
import "posix:env"
import "posix:io"
import "posix:process"
import { RunResult, LegacyCleanupFailed } from "posix:process"
import "file:./lib.uno" as lib
import { type Pred, Yes, No } from "file:./lib.uno"

type Message = Message(root: Value, text: String)
type ClientError = ClientError(message: String)
type Check = Check(ok: Pred, label: String)

export function main(): Int {
  return match list.head(of: lib.scriptArgs(unused: 0)) {
    None => {
      io.eprint(message: "usage: ./tools/lsp-parity-client.uno <uno-bin>")
      produce 2
    },
    Some(binary) => runClient(binary: binary),
  }
}

function runClient(binary: String): Int {
  let uri = "file:///tmp/uno-lsp-parity.uno"
  let importUri = "file:///tmp/uno-lsp-import.uno"
  let dependencyUri = "file:///tmp/uno-lsp-dependency.uno"
  let workspaceUri = "file:///tmp/uno-lsp-workspace.uno"
  let largeUri = "file:///tmp/uno-lsp-pressure.uno"
  let shapeUri = "file:///tmp/uno-lsp-shape.uno"
  let namedDependencyUri = "file:///tmp/uno-lsp-named-dependency.uno"
  let namedWorkspaceUri = "file:///tmp/uno-lsp-named-workspace.uno"
  let escapedDependencyUri = "file:///tmp/uno%20lsp/escaped-dependency.uno"
  let escapedWorkspaceUri = "file:///tmp/uno%20lsp/escaped-workspace.uno"
  let inferredHoverUri = "file:///tmp/uno-lsp-inferred-hover.uno"
  let declarationHoverUri = "file:///tmp/uno-lsp-declaration-hover.uno"
  let qualifiedDependencyUri = "file:///tmp/uno-lsp-qualified-dependency.uno"
  let qualifiedWorkspaceUri = "file:///tmp/uno-lsp-qualified-workspace.uno"
  let unrelatedExportUri = "file:///tmp/uno-lsp-unrelated-export.uno"
  let inferredMemberUri = "file:///tmp/uno-lsp-inferred-member.uno"
  let inferredModuleLetUri = "file:///tmp/uno-lsp-inferred-module-let.uno"
  let patternHoverUri = "file:///tmp/uno-lsp-pattern-hover.uno"
  let signatureNestingUri = "file:///tmp/uno-lsp-signature-nesting.uno"
  let signatureClampUri = "file:///tmp/uno-lsp-signature-clamp.uno"
  let cwd = lib.runStdoutBounded(cmd: "pwd", args: [], seconds: 10)
  if (string.length(of: cwd) == 0) {
    io.eprint(message: "error: cannot determine repository root")
    return 2
  }
  let toolUri = "file://" + fileUriPath(path: cwd + "/tools/lsp-hover-parity.uno", acc: "")
  let source = "type User = User(name: String, age: Int)\n"
    + "function add(left: Int, right: Int): Int {\n"
    + "  left\n"
    + "  return right\n"
    + "}\n"
    + "export function main(): Int {\n"
    + "  let local: Int = 1\n"
    + "  let user: User = User(name: \"A\", age: 2)\n"
    + "  inspect(user)\n"
    + "  return add(left: local, right: 2)\n"
    + "}\n"
  let inferredHoverSource = "import \"uno:result\"\n"
    + "type HostError =\n"
    + "  | HostInvalid\n"
    + "  | HostOverflow\n"
    + "  | HostDivisionByZero\n"
    + "function toHostInvalid(error: ArithError): HostError {\n"
    + "  return match error {\n"
    + "    Overflow => HostOverflow,\n"
    + "    DivisionByZero => HostDivisionByZero,\n"
    + "  }\n"
    + "}\n"
    + "export function inferred(len: Int): Result<Int, HostError> {\n"
    + "  let end = try len - 1 |> result.mapErr(to: toHostInvalid)\n"
    + "  inspect(end)\n"
    + "  return Ok(end)\n"
    + "}\n"
  let declarationHoverSource = "/// A generic envelope.\n"
    + "export type Envelope<T> =\n"
    + "  | Envelope(private value: T, count: Int)\n"
    + "  | Empty\n"
    + "/// Returns its argument.\n"
    + "export function identity<T>(value: T): T {\n"
    + "  return value\n"
    + "}\n"
    + "type Failure = Failure\n"
    + "/// Performs asynchronous work.\n"
    + "export async function work(value: Int): AsyncResult<Int, Failure> {\n"
    + "  return panic(\"hover fixture\")\n"
    + "}\n"
    + "extern \"m\" {\n"
    + "  function host(value: Int): String\n"
    + "}\n"
    + "export function useHost(value: Int): String {\n"
    + "  return host(value: value)\n"
    + "}\n"
  let inferredMemberSource = "type Entry = Entry(key: String, value: Int)\n"
    + "export function main(): Int {\n"
    + "  let entry = Entry(key: \"x\", value: 1)\n"
    + "  entry.\n"
    + "  return 0\n"
    + "}\n"
  let inferredModuleLetSource = "let top = Some(1)\n"
    + "export function main(): Option<Int> {\n"
    + "  return top\n"
    + "}\n"
  let patternHoverSource = "export function unwrap(input: Option<Int>): Int {\n"
    + "  return match input {\n"
    + "    None => 0,\n"
    + "    Some(amount) => amount,\n"
    + "  }\n"
    + "}\n"
  let signatureNestingSource =
    "function signatureProbe(payload: { points: List<Int> }, label: String, fallback: Int): Int {\n"
    + "  inspect(payload)\n"
    + "  inspect(label)\n"
    + "  return fallback\n"
    + "}\n"
    + "function main(): Int {\n"
    + "  return signatureProbe(payload: { points: [1, 2] }, label: \"a,b\", fallback: 0)\n"
    + "}\n"
  let signatureClampSource = "function pair(left: Int, right: Int): Int {\n"
    + "  return left\n"
    + "}\n"
    + "function main(): Int {\n"
    + "  return pair(left: 1, right: 2, extra: 0)\n"
    + "}\n"
  let largeSourceJson = pressureJson(
    rawUnit: "// bounded LSP transport and analysis pressure fixture\n",
    escapedUnit: "// bounded LSP transport and analysis pressure fixture\\n",
    target: 131072,
    used: 0,
    acc: "",
  )

  let requests = [
    "{\"jsonrpc\":\"2.0\",\"id\":\"init-λ\",\"method\":\"initialize\",\"params\":{}}",
    didOpen(uri: uri, version: 3, text: source),
    textRequest(id: 2, method: "textDocument/hover", uri: uri, line: 9, character: 20),
    textRequest(id: 3, method: "textDocument/definition", uri: uri, line: 9, character: 20),
    textRequest(id: 4, method: "textDocument/completion", uri: uri, line: 9, character: 2),
    textRequest(id: 5, method: "textDocument/signatureHelp", uri: uri, line: 9, character: 33),
    referencesRequest(id: 6, uri: uri, line: 9, character: 20, includeDeclaration: Yes),
    referencesRequest(id: 17, uri: uri, line: 9, character: 20, includeDeclaration: No),
    textOnlyRequest(id: 7, method: "textDocument/semanticTokens/full", uri: uri),
    textRequest(id: 8, method: "textDocument/prepareRename", uri: uri, line: 9, character: 9),
    "{\"jsonrpc\":\"2.0\",\"id\":\"missing-method\",\"method\":\"uno/notARealMethod\",\"params\":{}}",
    didChange(uri: uri, version: 4, text: "export function main(): Int {\n  produce 1\n}\n"),
    codeActionRequest(uri: uri),
    didChange(
      uri: uri,
      version: 5,
      text: "type User = User(name: String, age: Int)\n"
        + "export function main(): Int {\n"
        + "  let user: User = User(name: \"A\", age: 2)\n"
        + "  user.\n  return 0\n}\n",
    ),
    textRequest(id: 10, method: "textDocument/completion", uri: uri, line: 3, character: 7),
    didOpen(
      uri: importUri,
      version: 1,
      text: "import \"uno:list\"\nexport function main(): Int {\n  return list.length(of: [1])\n}\n",
    ),
    textRequest(id: 11, method: "textDocument/definition", uri: importUri, line: 2, character: 15),
    didOpen(
      uri: dependencyUri,
      version: 1,
      text: "export function identity(value: Int): Int {\n  return value\n}\n",
    ),
    didOpen(
      uri: workspaceUri,
      version: 1,
      text: "import \"file:./uno-lsp-dependency.uno\" as dependency\n"
        + "export function main(): Int {\n  return dependency.identity(value: 1)\n}\n",
    ),
    didChange(
      uri: dependencyUri,
      version: 2,
      text: "export function identity(value: Int): String {\n"
        + "  inspect(value)\n  return \"changed\"\n}\n",
    ),
    didOpen(
      uri: toolUri,
      version: 1,
      text: "import \"file:./lib.uno\" as lib\n"
        + "export function main(): Int {\n"
        + "    let args = lib.scriptArgs(unused: 0)\n"
        + "    inspect(args)\n    return 0\n}\n",
    ),
    textRequest(id: 12, method: "textDocument/hover", uri: toolUri, line: 2, character: 23),
    textRequest(id: 13, method: "textDocument/completion", uri: toolUri, line: 2, character: 22),
    textRequest(id: 14, method: "textDocument/signatureHelp", uri: toolUri, line: 2, character: 39),
    textRequest(id: 15, method: "textDocument/completion", uri: toolUri, line: 1, character: 0),
    textRequest(id: 23, method: "textDocument/definition", uri: toolUri, line: 2, character: 16),
    textRequest(id: 16, method: "textDocument/completion", uri: workspaceUri, line: 2, character: 23),
    didOpen(
      uri: shapeUri,
      version: 1,
      text: "type Entry = Entry(key: String, value: Int)\n"
        + "export function main(): Int {\n"
        + "  let entry: Entry = Entry(key: \"x\", value: 1)\n"
        + "  return entry.value\n}\n",
    ),
    textRequest(id: 18, method: "textDocument/definition", uri: shapeUri, line: 3, character: 17),
    textRequest(id: 19, method: "textDocument/hover", uri: shapeUri, line: 3, character: 17),
    textOnlyRequest(id: 22, method: "textDocument/documentSymbol", uri: shapeUri),
    rangedDidChange(uri: shapeUri),
    textRequest(id: 20, method: "textDocument/hover", uri: shapeUri, line: 3, character: 17),
    didOpen(
      uri: namedDependencyUri,
      version: 1,
      text: "export type Thing = Thing(value: Int)\n",
    ),
    didOpen(
      uri: namedWorkspaceUri,
      version: 1,
      text: "import { type Thing } from \"file:./uno-lsp-named-dependency.uno\"\n"
        + "export function make(): Thing {\n  return Thing(value: 1)\n}\n",
    ),
    textRequest(id: 21, method: "textDocument/definition", uri: namedWorkspaceUri, line: 1, character: 25),
    didOpen(
      uri: escapedDependencyUri,
      version: 1,
      text: "export function escaped(value: Int): Int {\n  return value\n}\n",
    ),
    didOpen(
      uri: escapedWorkspaceUri,
      version: 1,
      text: "import \"file:./escaped-dependency.uno\" as dependency\n"
        + "export function main(): Int {\n  return dependency.escaped(value: 1)\n}\n",
    ),
    textRequest(id: 24, method: "textDocument/completion", uri: escapedWorkspaceUri, line: 2, character: 24),
    didOpen(uri: inferredHoverUri, version: 1, text: inferredHoverSource),
    textRequest(id: 25, method: "textDocument/hover", uri: inferredHoverUri, line: 12, character: 6),
    didOpen(uri: declarationHoverUri, version: 1, text: declarationHoverSource),
    textRequest(id: 26, method: "textDocument/hover", uri: declarationHoverUri, line: 1, character: 13),
    textRequest(id: 27, method: "textDocument/hover", uri: declarationHoverUri, line: 5, character: 18),
    textRequest(id: 28, method: "textDocument/hover", uri: declarationHoverUri, line: 10, character: 24),
    textRequest(id: 44, method: "textDocument/hover", uri: declarationHoverUri, line: 17, character: 9),
    didOpen(
      uri: qualifiedDependencyUri,
      version: 1,
      text: "export function actual(): Int {\n  return 1\n}\n",
    ),
    didOpen(
      uri: qualifiedWorkspaceUri,
      version: 1,
      text: "import \"file:./uno-lsp-qualified-dependency.uno\" as dependency\n"
        + "export function main(): Int {\n  return dependency.missing()\n}\n",
    ),
    didOpen(
      uri: unrelatedExportUri,
      version: 1,
      text: "export function missing(): Int {\n  return 2\n}\n",
    ),
    textRequest(id: 29, method: "textDocument/definition", uri: qualifiedWorkspaceUri, line: 2, character: 23),
    textRequest(id: 40, method: "textDocument/completion", uri: inferredHoverUri, line: 13, character: 2),
    didOpen(uri: inferredMemberUri, version: 1, text: inferredMemberSource),
    textRequest(id: 41, method: "textDocument/completion", uri: inferredMemberUri, line: 3, character: 8),
    didOpen(uri: inferredModuleLetUri, version: 1, text: inferredModuleLetSource),
    textRequest(id: 42, method: "textDocument/hover", uri: inferredModuleLetUri, line: 2, character: 9),
    didOpen(uri: patternHoverUri, version: 1, text: patternHoverSource),
    textRequest(id: 43, method: "textDocument/hover", uri: patternHoverUri, line: 3, character: 20),
    didOpen(uri: signatureNestingUri, version: 1, text: signatureNestingSource),
    textRequest(id: 30, method: "textDocument/signatureHelp", uri: signatureNestingUri, line: 6, character: 59),
    textRequest(id: 31, method: "textDocument/signatureHelp", uri: signatureNestingUri, line: 6, character: 76),
    didOpen(uri: signatureClampUri, version: 1, text: signatureClampSource),
    textRequest(id: 32, method: "textDocument/signatureHelp", uri: signatureClampUri, line: 4, character: 39),
    didClose(uri: dependencyUri),
    "{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/didOpen\",\"params\":{"
      + "\"textDocument\":{\"uri\":" + quoted(value: largeUri)
      + ",\"languageId\":\"uno\",\"version\":99,\"text\":" + largeSourceJson + "}}}",
    didClose(uri: uri),
    didClose(uri: importUri),
    didClose(uri: workspaceUri),
    didClose(uri: toolUri),
    didClose(uri: shapeUri),
    didClose(uri: namedDependencyUri),
    didClose(uri: namedWorkspaceUri),
    didClose(uri: escapedDependencyUri),
    didClose(uri: escapedWorkspaceUri),
    didClose(uri: inferredHoverUri),
    didClose(uri: declarationHoverUri),
    didClose(uri: qualifiedDependencyUri),
    didClose(uri: qualifiedWorkspaceUri),
    didClose(uri: unrelatedExportUri),
    didClose(uri: inferredMemberUri),
    didClose(uri: inferredModuleLetUri),
    didClose(uri: patternHoverUri),
    didClose(uri: signatureNestingUri),
    didClose(uri: signatureClampUri),
    didClose(uri: largeUri),
    "{\"jsonrpc\":\"2.0\",\"method\":\"exit\"}",
  ]
  let timeoutBin = match env.get(name: "UNO_TIMEOUT_BIN") {
    Some(path) => path,
    None => if (lib.fileExists(path: "/opt/homebrew/bin/timeout") == Yes) {
      produce "/opt/homebrew/bin/timeout"
    } else {
      produce "/usr/bin/timeout"
    },
  }
  return match process.runWithInputLegacy(
    cmd: timeoutBin,
    args: [
      "--signal=TERM", "--kill-after=3s", "45s", "/usr/bin/env",
      "UNO_MAX_HEAP_BYTES=536870912", "UNO_STACK_SIZE=67108864", binary, "lsp",
    ],
    input: frameAll(requests: requests, acc: ""),
  ) {
    Err(error) => {
      io.eprint(message: "error: cannot run bounded LSP server: " + error.message)
      produce 2
    },
    Ok(LegacyCleanupFailed(=child, errors)) => process.abortAfterCleanupFailure(
      process: child,
      errors: errors,
      operation: "lsp-parity-client.run",
    ),
    Ok(RunResult(exitCode, stdout, stderr)) => if (exitCode != 0) {
      io.eprint(
        message: "error: LSP exited " + int.toString(of: exitCode) + "\n" + stderr,
      )
      produce 1
    } else {
      produce match parseFrames(rest: stdout, acc: []) {
        Err(error) => {
          io.eprint(message: "error: invalid LSP output: " + error.message)
          produce 1
        },
        Ok(messages) => validate(
          messages: messages,
          uri: uri,
          workspaceUri: workspaceUri,
          shapeUri: shapeUri,
          namedDependencyUri: namedDependencyUri,
          largeUri: largeUri,
        ),
      }
    },
  }
}

function validate(
  messages: List<Message>,
  uri: String,
  workspaceUri: String,
  shapeUri: String,
  namedDependencyUri: String,
  largeUri: String,
): Int {
  let checks = [
    Check(ok: responseStringContainsAll(messages: messages, id: "init-λ", needles: ["\"hoverProvider\":true"]), label: "string JSON-RPC ids and initialize"),
    Check(ok: notificationExists(messages, method: "textDocument/publishDiagnostics", required: [quoted(value: uri), "\"version\":3"], forbidden: []), label: "versioned diagnostics"),
    Check(ok: responseIntContainsAll(messages: messages, id: 2, needles: ["local: Int"]), label: "local annotated hover"),
    Check(ok: responseIntContainsAll(messages: messages, id: 3, needles: ["\"start\":{\"line\":6"]), label: "local go-to-definition"),
    Check(ok: responseIntContainsAll(messages: messages, id: 4, needles: ["\"label\":\"local\"", "\"label\":\"user\""]), label: "scope-aware local completion"),
    Check(ok: responseIntContainsAll(messages: messages, id: 5, needles: ["\"activeParameter\":1", "left: Int", "right: Int"]), label: "signature parameters and active argument"),
    Check(ok: resultLocations(messages: messages, id: 6, uri: uri, expected: 2), label: "local references stay in document scope"),
    Check(ok: semanticHasKind(messages: messages, id: 7, kind: 9), label: "constructors use semantic constant token"),
    Check(ok: responseIntContainsAll(messages: messages, id: 8, needles: ["\"placeholder\":\"add\""]), label: "prepare rename resolves a real symbol"),
    Check(ok: responseStringContainsAll(messages: messages, id: "missing-method", needles: ["\"code\":-32601"]), label: "unknown request returns MethodNotFound"),
    Check(ok: responseIntContainsAll(messages: messages, id: 9, needles: [quoted(value: uri), "\"newText\":\"return\""]), label: "diagnostic quick-fix code action"),
    Check(ok: responseIntContainsAll(messages: messages, id: 10, needles: ["\"label\":\"name\"", "\"label\":\"age\""]), label: "type-aware shape field completion"),
    Check(ok: responseIntContainsAll(messages: messages, id: 11, needles: ["lib/std/uno/list.uno", "\"range\":"]), label: "stdlib module-member definition"),
    Check(ok: responseIntContainsAll(messages: messages, id: 12, needles: ["function scriptArgs(unused: Int): List<String>", "argv without the process name", "\"character\":19", "\"character\":29"]), label: "imported member hover includes signature, documentation, and range"),
    Check(ok: responseContainsAllWithout(messages, id: 13, required: ["\"label\":\"scriptArgs\""], forbidden: ["\"label\":\"let\""]), label: "partially typed relative file-module completion stays member-only"),
    Check(ok: responseIntContainsAll(messages: messages, id: 14, needles: ["scriptArgs(unused: Int): List<String>", "unused: Int"]), label: "relative file-module signature help"),
    Check(ok: responseIntContainsAll(messages: messages, id: 15, needles: ["\"label\":\"lib\"", "\"kind\":9"]), label: "import binders in ordinary completion"),
    Check(ok: responseIntContainsAll(messages: messages, id: 23, needles: ["/tools/lib.uno", "\"line\":0"]), label: "module-binder definition resolves to module file"),
    Check(ok: responseContainsAllWithout(messages, id: 16, required: ["\"label\":\"identity\""], forbidden: ["\"label\":\"return\""]), label: "unsaved relative module member completion"),
    Check(ok: resultLocations(messages: messages, id: 17, uri: uri, expected: 1), label: "references honors includeDeclaration false"),
    Check(ok: responseIntContainsAll(messages: messages, id: 18, needles: [quoted(value: shapeUri), "\"line\":0"]), label: "shape-field definition resolves to declared field"),
    Check(ok: responseIntContainsAll(messages: messages, id: 19, needles: ["value: Int"]), label: "shape-field hover includes field type"),
    Check(ok: responseIntContainsAll(messages: messages, id: 22, needles: ["\"name\":\"Entry\"", "\"kind\":10", "\"character\":5", "\"kind\":22"]), label: "document symbols use precise selections and ADT children"),
    Check(ok: all(predicates: [notificationExists(messages, method: "window/logMessage", required: ["ignoring ranged didChange"], forbidden: []), responseIntContainsAll(messages: messages, id: 20, needles: ["value: Int"])]), label: "ranged didChange is rejected without corrupting the snapshot"),
    Check(ok: responseIntContainsAll(messages: messages, id: 21, needles: [quoted(value: namedDependencyUri), "\"line\":0"]), label: "named-import definition resolves through its module"),
    Check(ok: responseIntContainsAll(messages: messages, id: 24, needles: ["\"label\":\"escaped\""]), label: "percent-decoded file URI module resolution"),
    Check(ok: responseContainsAllWithout(messages, id: 25, required: ["end: Int"], forbidden: ["end: _"]), label: "unannotated composite local hover uses checker inference"),
    Check(ok: responseIntContainsAll(messages: messages, id: 26, needles: ["export type Envelope<T> = Envelope(private value: T, count: Int) | Empty", "A generic envelope."]), label: "ADT hover includes export, generics, constructor shapes, and privacy"),
    Check(ok: responseIntContainsAll(messages: messages, id: 27, needles: ["export function identity<T>(value: T): T", "Returns its argument."]), label: "function hover includes export and generics"),
    Check(ok: responseIntContainsAll(messages: messages, id: 28, needles: ["export async function work(value: Int): AsyncResult<Int, Failure>", "Performs asynchronous work."]), label: "function hover includes export and async modifier"),
    Check(ok: responseIntContainsAll(messages: messages, id: 44, needles: ["extern fn host(...): String"]), label: "extern function hover includes its declared return type"),
    Check(ok: responseIntContainsAll(messages: messages, id: 29, needles: ["\"result\":null"]), label: "missing qualified member does not resolve to an unrelated open export"),
    Check(ok: responseIntContainsAll(messages: messages, id: 40, needles: ["\"label\":\"end\"", "\"detail\":\"Int\""]), label: "ordinary completion uses checker type for composite local"),
    Check(ok: responseContainsAllWithout(messages, id: 41, required: ["\"label\":\"key\"", "\"label\":\"value\""], forbidden: ["\"label\":\"return\""]), label: "member completion uses inferred nominal local type"),
    Check(ok: responseIntContainsAll(messages: messages, id: 42, needles: ["top: Option<Int>"]), label: "module let hover uses checker-inferred type"),
    Check(ok: responseIntContainsAll(messages: messages, id: 43, needles: ["amount: Int"]), label: "match-pattern binding hover uses checker inference"),
    Check(ok: responseIntContainsAll(messages: messages, id: 30, needles: ["\"activeParameter\":1"]), label: "signature help ignores commas inside nested record/list delimiters"),
    Check(ok: responseIntContainsAll(messages: messages, id: 31, needles: ["\"activeParameter\":2"]), label: "signature help ignores commas inside strings"),
    Check(ok: responseIntContainsAll(messages: messages, id: 32, needles: ["\"activeParameter\":1"]), label: "signature help clamps the active parameter to the declared signature"),
    Check(ok: notificationExists(messages, method: "textDocument/publishDiagnostics", required: [quoted(value: workspaceUri), "\"version\":1", "\"diagnostics\":[]"], forbidden: []), label: "unsaved file-import workspace checking"),
    Check(ok: notificationExists(messages, method: "textDocument/publishDiagnostics", required: [quoted(value: workspaceUri), "\"version\":1"], forbidden: ["\"diagnostics\":[]"]), label: "dependent diagnostics refresh after unsaved change"),
    Check(ok: notificationCount(messages, method: "textDocument/publishDiagnostics", required: [quoted(value: workspaceUri), "\"version\":1"], forbidden: ["\"diagnostics\":[]"], atLeast: 2), label: "dependent diagnostics refresh after dependency close"),
    Check(ok: notificationExists(messages, method: "textDocument/publishDiagnostics", required: [quoted(value: largeUri), "\"version\":99", "\"diagnostics\":[]"], forbidden: []), label: "128 KiB bounded pressure regression"),
    Check(ok: notificationExists(messages, method: "textDocument/publishDiagnostics", required: [quoted(value: uri), "\"diagnostics\":[]"], forbidden: ["\"version\":"]), label: "didClose clears diagnostics"),
  ]
  return runChecks(checks: checks, failures: 0)
}

function runChecks(checks: List<Check>, failures: Int): Int {
  return match checks {
    [] => if (failures == 0) { produce 0 } else { produce 1 },
    [Check(ok: Yes, label: label), ...rest] => {
      io.print(message: "PASS " + label)
      produce runChecks(checks: rest, failures: failures)
    },
    [Check(ok: No, label: label), ...rest] => {
      io.eprint(message: "FAIL " + label)
      let next = match failures + 1 { Ok(value) => value, Err(_) => failures }
      produce runChecks(checks: rest, failures: next)
    },
  }
}

function didOpen(uri: String, version: Int, text: String): String {
  return "{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/didOpen\",\"params\":{"
    + "\"textDocument\":{\"uri\":" + quoted(value: uri)
    + ",\"languageId\":\"uno\",\"version\":" + int.toString(of: version)
    + ",\"text\":" + quoted(value: text) + "}}}"
}

function didChange(uri: String, version: Int, text: String): String {
  return "{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/didChange\",\"params\":{"
    + "\"textDocument\":{\"uri\":" + quoted(value: uri) + ",\"version\":"
    + int.toString(of: version) + "},\"contentChanges\":[{\"text\":" + quoted(value: text) + "}]}}"
}

function rangedDidChange(uri: String): String {
  return "{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/didChange\",\"params\":{"
    + "\"textDocument\":{\"uri\":" + quoted(value: uri) + ",\"version\":2},"
    + "\"contentChanges\":[{\"range\":{\"start\":{\"line\":0,\"character\":0},"
    + "\"end\":{\"line\":0,\"character\":1}},\"text\":\"BROKEN\"}]}}"
}

function didClose(uri: String): String {
  return "{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/didClose\",\"params\":{"
    + "\"textDocument\":{\"uri\":" + quoted(value: uri) + "}}}"
}

function textRequest(id: Int, method: String, uri: String, line: Int, character: Int): String {
  return "{\"jsonrpc\":\"2.0\",\"id\":" + int.toString(of: id)
    + ",\"method\":" + quoted(value: method) + ",\"params\":{\"textDocument\":{\"uri\":"
    + quoted(value: uri) + "},\"position\":{\"line\":" + int.toString(of: line)
    + ",\"character\":" + int.toString(of: character) + "}}}"
}

function textOnlyRequest(id: Int, method: String, uri: String): String {
  return "{\"jsonrpc\":\"2.0\",\"id\":" + int.toString(of: id)
    + ",\"method\":" + quoted(value: method) + ",\"params\":{\"textDocument\":{\"uri\":"
    + quoted(value: uri) + "}}}"
}

function referencesRequest(
  id: Int,
  uri: String,
  line: Int,
  character: Int,
  includeDeclaration: Pred,
): String {
  let include = match includeDeclaration { Yes => "true", No => "false" }
  return "{\"jsonrpc\":\"2.0\",\"id\":" + int.toString(of: id)
    + ",\"method\":\"textDocument/references\",\"params\":{\"textDocument\":{\"uri\":"
    + quoted(value: uri) + "},\"position\":{\"line\":" + int.toString(of: line)
    + ",\"character\":" + int.toString(of: character)
    + "},\"context\":{\"includeDeclaration\":" + include + "}}}"
}

function codeActionRequest(uri: String): String {
  return "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"textDocument/codeAction\",\"params\":{"
    + "\"textDocument\":{\"uri\":" + quoted(value: uri) + "},\"range\":{"
    + "\"start\":{\"line\":1,\"character\":2},\"end\":{\"line\":1,\"character\":9}},"
    + "\"context\":{\"diagnostics\":[]}}}"
}

function frameAll(requests: List<String>, acc: String): String {
  return match requests {
    [] => acc,
    [body, ...rest] => frameAll(requests: rest, acc: acc + frame(body: body)),
  }
}

function frame(body: String): String {
  return "Content-Length: " + int.toString(of: string.utf8ByteLength(of: body))
    + "\u{D}\n\u{D}\n" + body
}

function parseFrames(rest: String, acc: List<Message>): Result<List<Message>, ClientError> {
  if (string.length(of: rest) == 0) {
    return Ok(list.reverse(of: acc))
  }
  let boundary = indexOf(haystack: rest, needle: "\u{D}\n\u{D}\n", at: 0)
  if (boundary < 0 || startsWith(text: rest, prefix: "Content-Length: ") == No) {
    return Err(ClientError(message: "missing Content-Length frame header"))
  }
  let lengthText = string.slice(of: rest, from: 16, to: boundary)
  return match int.fromString(of: lengthText) {
    Err(_) => Err(ClientError(message: "invalid Content-Length `" + lengthText + "`")),
    Ok(byteLength) => {
      let bodyStart = checkedAdd(left: boundary, right: 4)
      let afterHeader = string.slice(of: rest, from: bodyStart, to: string.length(of: rest))
      produce match utf8Prefix(
        text: afterHeader,
        targetBytes: byteLength,
        at: 0,
        usedBytes: 0,
      ) {
        Err(error) => Err(error),
        Ok(body) => match json.parse(source: body) {
          Err(_) => Err(ClientError(message: "invalid JSON response body")),
          Ok(root) => {
            let remaining = string.slice(
              of: afterHeader,
              from: string.length(of: body),
              to: string.length(of: afterHeader),
            )
            produce parseFrames(
              rest: remaining,
              acc: list.prepend(item: Message(root: root, text: body), onto: acc),
            )
          },
        },
      }
    },
  }
}

function utf8Prefix(
  text: String,
  targetBytes: Int,
  at: Int,
  usedBytes: Int,
): Result<String, ClientError> {
  if (usedBytes == targetBytes) {
    return Ok(string.slice(of: text, from: 0, to: at))
  }
  if (at >= string.length(of: text)) {
    return Err(ClientError(message: "truncated LSP response body"))
  }
  let nextAt = checkedAdd(left: at, right: 1)
  let ch = string.slice(of: text, from: at, to: nextAt)
  let nextBytes = checkedAdd(left: usedBytes, right: string.utf8ByteLength(of: ch))
  if (nextBytes > targetBytes) {
    return Err(ClientError(message: "Content-Length splits a UTF-8 scalar"))
  }
  return utf8Prefix(
    text: text,
    targetBytes: targetBytes,
    at: nextAt,
    usedBytes: nextBytes,
  )
}

function responseIntContainsAll(messages: List<Message>, id: Int, needles: List<String>): Pred {
  return match responseByIntId(messages: messages, id: id) {
    None => No,
    Some(message) => containsAll(text: message.text, needles: needles),
  }
}

function responseStringContainsAll(messages: List<Message>, id: String, needles: List<String>): Pred {
  return match responseByStringId(messages: messages, id: id) {
    None => No,
    Some(message) => containsAll(text: message.text, needles: needles),
  }
}

function responseContainsAllWithout(
  messages: List<Message>,
  id: Int,
  required: List<String>,
  forbidden: List<String>,
): Pred {
  return match responseByIntId(messages: messages, id: id) {
    None => No,
    Some(message) => if (containsAll(text: message.text, needles: required) == Yes
      && containsNone(text: message.text, needles: forbidden) == Yes) {
      produce Yes
    } else {
      produce No
    },
  }
}

function responseByIntId(messages: List<Message>, id: Int): Option<Message> {
  return match messages {
    [] => None,
    [message, ...rest] => match jsonMember(root: message.root, key: "id") {
      Some(JsonInt(found)) => if (found == id) { produce Some(message) } else {
          produce responseByIntId(messages: rest, id: id)
      },
      Some(_) => responseByIntId(messages: rest, id: id),
      None => responseByIntId(messages: rest, id: id),
    },
  }
}

function responseByStringId(messages: List<Message>, id: String): Option<Message> {
  return match messages {
    [] => None,
    [message, ...rest] => match jsonMember(root: message.root, key: "id") {
      Some(JsonString(found)) => if (found == id) { produce Some(message) } else {
          produce responseByStringId(messages: rest, id: id)
      },
      Some(_) => responseByStringId(messages: rest, id: id),
      None => responseByStringId(messages: rest, id: id),
    },
  }
}

function notificationExists(
  messages: List<Message>,
  method: String,
  required: List<String>,
  forbidden: List<String>,
): Pred {
  return notificationCount(
    messages: messages,
    method: method,
    required: required,
    forbidden: forbidden,
    atLeast: 1,
  )
}

function notificationCount(
  messages: List<Message>,
  method: String,
  required: List<String>,
  forbidden: List<String>,
  atLeast: Int,
): Pred {
  return notificationCountGo(
    messages: messages,
    method: method,
    required: required,
    forbidden: forbidden,
    count: 0,
    atLeast: atLeast,
  )
}

function notificationCountGo(
  messages: List<Message>,
  method: String,
  required: List<String>,
  forbidden: List<String>,
  count: Int,
  atLeast: Int,
): Pred {
  if (count >= atLeast) {
    return Yes
  }
  return match messages {
    [] => No,
    [message, ...rest] => {
      let matches = match jsonMember(root: message.root, key: "method") {
        Some(JsonString(found)) => if (found == method
            && containsAll(text: message.text, needles: required) == Yes
            && containsNone(text: message.text, needles: forbidden) == Yes) {
            produce Yes
          } else {
            produce No
          },
        Some(_) => No,
        None => No,
      }
      let next = match matches {
        Yes => checkedAdd(left: count, right: 1),
        No => count,
      }
      produce notificationCountGo(
        messages: rest,
        method: method,
        required: required,
        forbidden: forbidden,
        count: next,
        atLeast: atLeast,
      )
    },
  }
}

function resultLocations(messages: List<Message>, id: Int, uri: String, expected: Int): Pred {
  return match responseByIntId(messages: messages, id: id) {
    None => No,
    Some(message) => match jsonMember(root: message.root, key: "result") {
      None => No,
      Some(JsonArray(items)) => match list.length(of: items) {
          Ok(length) => if (length == expected && locationsUseUri(items: items, uri: uri) == Yes) {
            produce Yes
          } else {
            produce No
          },
          Err(_) => No,
      },
      Some(_) => No,
    },
  }
}

function locationsUseUri(items: List<Value>, uri: String): Pred {
  return match items {
    [] => Yes,
    [item, ...rest] => match jsonMember(root: item, key: "uri") {
      None => No,
      Some(JsonString(found)) => if (found == uri) {
          produce locationsUseUri(items: rest, uri: uri)
        } else {
          produce No
        },
      Some(_) => No,
    },
  }
}

function semanticHasKind(messages: List<Message>, id: Int, kind: Int): Pred {
  return match responseByIntId(messages: messages, id: id) {
    None => No,
    Some(message) => match jsonMember(root: message.root, key: "result") {
      None => No,
      Some(result) => match jsonMember(root: result, key: "data") {
        None => No,
        Some(JsonArray(values)) => semanticHasKindGo(values: values, index: 0, kind: kind),
        Some(_) => No,
      },
    },
  }
}

function semanticHasKindGo(values: List<Value>, index: Int, kind: Int): Pred {
  return match values {
    [] => No,
    [value, ...rest] => {
      let position = match index % 5 { Ok(found) => found, Err(_) => -1 }
      let matches = if (position == 3) {
        produce match value {
          JsonInt(found) => if (found == kind) { produce Yes } else { produce No },
          _ => No,
        }
      } else {
        produce No
      }
      produce match matches {
        Yes => Yes,
        No => semanticHasKindGo(
          values: rest,
          index: checkedAdd(left: index, right: 1),
          kind: kind,
        ),
      }
    },
  }
}

function jsonMember(root: Value, key: String): Option<Value> {
  return match root {
    JsonObject(fields) => dict.get(dict: fields, key: key),
    _ => None,
  }
}

function containsAll(text: String, needles: List<String>): Pred {
  return match needles {
    [] => Yes,
    [needle, ...rest] => if (lib.contains(s: text, needle: needle) == Yes) {
      produce containsAll(text: text, needles: rest)
    } else {
      produce No
    },
  }
}

function containsNone(text: String, needles: List<String>): Pred {
  return match needles {
    [] => Yes,
    [needle, ...rest] => if (lib.contains(s: text, needle: needle) == Yes) {
      produce No
    } else {
      produce containsNone(text: text, needles: rest)
    },
  }
}

function all(predicates: List<Pred>): Pred {
  return match predicates {
    [] => Yes,
    [Yes, ...rest] => all(predicates: rest),
    [No, ..._] => No,
  }
}

function quoted(value: String): String {
  return "\"" + escapeJson(rest: value, acc: "") + "\""
}

function escapeJson(rest: String, acc: String): String {
  let length = string.length(of: rest)
  if (length == 0) {
    return acc
  }
  let ch = string.slice(of: rest, from: 0, to: 1)
  let piece = if (ch == "\\") {
    produce "\\\\"
  } else if (ch == "\"") {
    produce "\\\""
  } else if (ch == "\n") {
    produce "\\n"
  } else if (ch == "\u{D}") {
    produce "\\r"
  } else if (ch == "\t") {
    produce "\\t"
  } else {
    produce ch
  }
  return escapeJson(rest: string.slice(of: rest, from: 1, to: length), acc: acc + piece)
}

function fileUriPath(path: String, acc: String): String {
  let length = string.length(of: path)
  if (length == 0) {
    return acc
  }
  let ch = string.slice(of: path, from: 0, to: 1)
  let encoded = if (ch == "%") {
    produce "%25"
  } else if (ch == " ") {
    produce "%20"
  } else if (ch == "#") {
    produce "%23"
  } else if (ch == "?") {
    produce "%3F"
  } else {
    produce ch
  }
  return fileUriPath(
    path: string.slice(of: path, from: 1, to: length),
    acc: acc + encoded,
  )
}

function pressureJson(
  rawUnit: String,
  escapedUnit: String,
  target: Int,
  used: Int,
  acc: String,
): String {
  if (used == target) {
    return "\"" + acc + "\""
  }
  let unitLength = string.utf8ByteLength(of: rawUnit)
  let nextUsed = checkedAdd(left: used, right: unitLength)
  if (nextUsed <= target) {
    return pressureJson(
      rawUnit: rawUnit,
      escapedUnit: escapedUnit,
      target: target,
      used: nextUsed,
      acc: acc + escapedUnit,
    )
  }
  let remaining = match target - used {
    Ok(value) => value,
    Err(_) => panic("pressure fixture length underflow"),
  }
  let tail = string.slice(of: rawUnit, from: 0, to: remaining)
  return "\"" + acc + escapeJson(rest: tail, acc: "") + "\""
}

function startsWith(text: String, prefix: String): Pred {
  let prefixLength = string.length(of: prefix)
  if (prefixLength > string.length(of: text)) {
    return No
  }
  if (string.slice(of: text, from: 0, to: prefixLength) == prefix) {
    return Yes
  } else {
    return No
  }
}

function indexOf(haystack: String, needle: String, at: Int): Int {
  let haystackLength = string.length(of: haystack)
  let needleLength = string.length(of: needle)
  let end = checkedAdd(left: at, right: needleLength)
  if (end > haystackLength) {
    return -1
  }
  if (string.slice(of: haystack, from: at, to: end) == needle) {
    return at
  }
  return indexOf(haystack: haystack, needle: needle, at: checkedAdd(left: at, right: 1))
}

function checkedAdd(left: Int, right: Int): Int {
  return match left + right {
    Ok(value) => value,
    Err(_) => panic("LSP parity client integer overflow"),
  }
}
