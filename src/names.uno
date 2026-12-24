// Compiler-private binding identities. Source identifiers cannot contain '$'.
// Protocol namespaces encode complete import specifiers; schema temporaries
// encode their source position and purpose inside the generated lexical scope.

import "uno:bytes" as bytes
import { type Bytes } from "uno:bytes"
import "file:./defect.uno" as defect
import "file:./util.uno" as util
import { type Pred, Yes, No } from "file:./util.uno"

let protocolPrefix: String = "$uno$protocol$"

export type SchemaNameRole =
  | SchemaInput
  | SchemaDepth
  | SchemaMembers
  | SchemaEntries
  | SchemaField(index: Int)

export function protocolModuleAlias(importPath: String): String {
  return encodedBytes(input: bytes.fromUtf8(of: importPath), at: 0, output: protocolPrefix)
}

export function isProtocolModuleAlias(value: String): Pred {
  return util.startsWith(s: value, prefix: protocolPrefix)
}

function encodedBytes(input: Bytes, at: Int, output: String): String {
  if (at == bytes.length(of: input)) {
    return output
  }
  let byte = match bytes.readU8(of: input, at: at) {
    Ok(value) => value,
    Err(_) => 0,
  }
  let high = match byte / 16 {
    Ok(value) => value,
    Err(_) => byte,
  }
  let low = match byte % 16 {
    Ok(value) => value,
    Err(_) => byte,
  }
  let next = match at + 1 {
    Ok(value) => value,
    Err(_) => at,
  }
  return encodedBytes(
    input: input,
    at: next,
    output: output + util.charAt(s: "0123456789abcdef", i: high)
      + util.charAt(s: "0123456789abcdef", i: low),
  )
}

export function schemaName(role: SchemaNameRole, at: Int): String {
  if (at < 0) {
    return defect.mark(reason: "a schema temporary has a negative source position")
  }
  let purpose = match role {
    SchemaInput => "input",
    SchemaDepth => "depth",
    SchemaMembers => "members",
    SchemaEntries => "entries",
    SchemaField(index) => if (index < 0) {
      produce defect.mark(reason: "a schema field temporary has a negative index")
    } else {
      produce "field$" + util.intToString(n: index)
    },
  }
  return "$uno$schema$" + purpose + "$" + util.intToString(n: at)
}

export type CallNameRole = CallCallee | CallSubject | CallArgument(index: Int)

export function callName(role: CallNameRole, at: Int): String {
  if (at < 0) { return defect.mark(reason: "a call temporary has a negative source position") }
  let purpose = match role {
    CallCallee => "callee",
    CallSubject => "subject",
    CallArgument(index) => if (index < 0) {
      produce defect.mark(reason: "a call argument temporary has a negative index")
    } else { produce "argument$" + util.intToString(n: index) },
  }
  return "$uno$call$" + util.intToString(n: at) + "$" + purpose
}

export type WebNameRole =
  | WebBinding(path: String)
  | WebPatternSubject(path: String)
  | WebKeyword(name: String)
  | WebRuntime
  | WebDictionary
  | WebMatch
  | WebPipe
  | WebResult
  | WebError
  | WebTailMarker
  | WebTailArguments
  | WebSome
  | WebNone
  | WebOk
  | WebErr
  | WebOverflow
  | WebDivisionByZero

export function payloadName(at: Int): String {
  if (at < 0) { return defect.mark(reason: "a payload temporary has a negative source position") }
  return "$uno$payload$" + util.intToString(n: at)
}

export function webName(role: WebNameRole): String {
  return match role {
    WebBinding(path) => encodedBytes(input: bytes.fromUtf8(of: path), at: 0, output: "$uno$binding$"),
    WebPatternSubject(path) => encodedBytes(input: bytes.fromUtf8(of: path), at: 0, output: "$uno$patternSubject$"),
    WebKeyword(name) => encodedBytes(input: bytes.fromUtf8(of: name), at: 0, output: "$uno$keyword$"),
    WebRuntime => "$uno$runtime",
    WebDictionary => "$uno$dictionary",
    WebMatch => "$uno$match",
    WebPipe => "$uno$pipe",
    WebResult => "$uno$result",
    WebError => "$uno$error",
    WebTailMarker => "$uno$tailMarker",
    WebTailArguments => "$uno$tailArguments",
    WebSome => "$uno$some",
    WebNone => "$uno$none",
    WebOk => "$uno$ok",
    WebErr => "$uno$err",
    WebOverflow => "$uno$overflow",
    WebDivisionByZero => "$uno$divisionByZero",
  }
}
