// Word count — portable list/string logic with POSIX I/O.
//
//   uno build --target posix examples/posix/wordcount/main.uno --out /tmp/uno-wc
//   /tmp/uno-wc/main /path/to/file.txt

import "uno:list"
import "uno:string"
import "uno:int"
import "posix:io"
import "posix:fs"
import "posix:env"
import "posix:path"
import { type Path } from "posix:path"

export function main(): Result<Int, ArithError> {
  let argv = env.args(unused: 0)
  let fileName = match list.tail(of: argv) {
    None => "",
    Some(rest) => match list.head(of: rest) {
      None => "",
      Some(p) => p,
    },
  }

  if (string.length(of: fileName) == 0) {
    io.eprint(message: "usage: wordcount <file>")
    return Ok(2)
  }

  return match path.fromString(value: fileName) {
    Err(e) => {
      io.eprint(message: "invalid path: " + e.message)
      produce Ok(1)
    },
    Ok(validatedPath) => countFile(path: validatedPath),
  }
}

function countFile(path: Path): Result<Int, ArithError> {
  let readRes = fs.readText(path: path, maximumBytes: 67108864)
  let text = match readRes {
    Ok(t) => t,
    Err(e) => {
      io.eprint(message: "read failed: " + e.message)
      produce ""
    },
  }
  let words = countWords(of: text)
  let lines = countLines(of: text)
  let chars = string.length(of: text)

  if (match readRes | Err(_) => true | Ok(_) => false) {
    return Ok(1)
  }

  io.print(message: "lines " + int.toString(of: lines))
  io.print(message: "words " + int.toString(of: words))
  io.print(message: "chars " + int.toString(of: chars))
  return Ok(0)
}

function countLines(of: String): Int {
  return countLinesGo(rest: of, acc: 0, saw: false)
}

function countLinesGo(rest: String, acc: Int, saw: Bool): Int {
  let n = string.length(of: rest)
  if (n == 0) {
    return saw ? match acc + 1 {
      Ok(v) => v,
      Err(_) => acc,
    } : acc
  }

  let ch = string.slice(of: rest, from: 0, to: 1)
  let more = string.slice(of: rest, from: 1, to: n)
  if (ch == "\n") {
    let next = match acc + 1 {
      Ok(v) => v,
      Err(_) => acc,
    }
    return countLinesGo(rest: more, acc: next, saw: false)
  }

  return countLinesGo(rest: more, acc: acc, saw: true)
}

function countWords(of: String): Int {
  return countWordsGo(rest: of, acc: 0, inWord: false)
}

function countWordsGo(rest: String, acc: Int, inWord: Bool): Int {
  let n = string.length(of: rest)
  if (n == 0) {
    return acc
  }

  let ch = string.slice(of: rest, from: 0, to: 1)
  let more = string.slice(of: rest, from: 1, to: n)
  let space = ch == " " || ch == "\n" || ch == "\t"
  if (space) {
    return countWordsGo(rest: more, acc: acc, inWord: false)
  }

  if (inWord) {
    return countWordsGo(rest: more, acc: acc, inWord: true)
  }

  let next = match acc + 1 {
    Ok(v) => v,
    Err(_) => acc,
  }
  return countWordsGo(rest: more, acc: next, inWord: true)
}
