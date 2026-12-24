// Dynamic JSON tool — parse, transform, write, and re-read.

import "uno:json_value" as json
import { JsonArray, JsonInt } from "uno:json_value"
import "uno:list"
import "uno:string"
import "posix:io"
import "posix:fs"
import "posix:env"
import "posix:path"
import { type Path } from "posix:path"

export function main(): Result<Int, ArithError> {
  let outPath = match env.args(unused: 0) {
    Ok([_, given, ..._]) => given,
    Ok(_) => "/tmp/uno-json-tool-out.json",
    Err(error) => {
      io.eprint(message: error.message)
      produce ""
    },
  }
  if (outPath == "") {
    io.eprint(message: "usage: json_tool [output]")
    return Ok(2)
  }
  let document = JsonArray([1, 2, 3, 4, 5] |> list.map(transform: (n) => JsonInt(n)))
  let text = match json.stringify(value: document) {
    Ok(value) => value,
    Err(e) => {
      io.eprint(message: "encode failed: " + e.message)
      produce ""
    },
  }
  if (string.length(of: text) == 0) { return Ok(1) }

  return match path.fromString(value: outPath) {
    Err(e) => {
      io.eprint(message: "invalid output path: " + e.message)
      produce Ok(1)
    },
    Ok(validatedPath) => run(file: validatedPath, text: text, displayPath: outPath),
  }
}

function run(file: Path, text: String, displayPath: String): Result<Int, ArithError> {
  let writeCode = match fs.writeText(path: file, contents: text) {
    Err(e) => {
      io.eprint(message: "write failed: " + e.message)
      produce 1
    },
    Ok(_) => {
      io.print(message: "wrote " + displayPath)
      produce 0
    },
  }
  if (writeCode != 0) { return Ok(writeCode) }
  let back = match fs.readText(path: file, maximumBytes: 1048576) {
    Ok(value) => value,
    Err(e) => {
      io.eprint(message: "read failed: " + e.message)
      produce ""
    },
  }
  if (string.length(of: back) == 0) { return Ok(1) }

  return match json.parse(source: back) {
    Err(e) => {
      io.eprint(message: "parse failed: " + e.message)
      produce Ok(1)
    },
    Ok(value) => match json.stringify(value: value) {
      Ok(again) => if (again == text) {
        io.print(message: "round-trip ok: " + again)
        produce Ok(0)
      } else {
        io.eprint(message: "round-trip mismatch: " + again)
        produce Ok(1)
      },
      Err(e) => {
        io.eprint(message: "encode failed: " + e.message)
        produce Ok(1)
      },
    },
  }
}
