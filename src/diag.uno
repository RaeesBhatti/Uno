// Diagnostics for the self-hosted compiler.

import "uno:string"
import "uno:int"
import "uno:list"
import "file:./util.uno" as util

export type Span = Span(start: Int, end: Int)

export type Severity =
  | Error
  | Warning

export type Diagnostic = Diagnostic(
  code: String,
  span: Span,
  message: String,
  hint: Option<String>,
)

export function span(start: Int, end: Int): Span {
  return Span(start: start, end: end)
}

export function error(code: String, span: Span, message: String): Diagnostic {
  return Diagnostic(code: code, span: span, message: message, hint: None)
}

export function errorHint(
  code: String,
  span: Span,
  message: String,
  hint: String,
): Diagnostic {
  return Diagnostic(code: code, span: span, message: message, hint: Some(hint))
}

/// Line/column (1-based) for a byte/code-point offset into source.
export type LineCol = LineCol(line: Int, col: Int)

export function lineCol(source: String, offset: Int): LineCol {
  // Clamp offset to source length first so a bad span cannot recurse without bound.
  let n = string.length(of: source)
  let off = if (offset < 0) {
    produce 0
  } else if (offset < n) {
    produce offset
  } else {
    produce n
  }
  return lineColGo(source: source, offset: off, i: 0, line: 1, col: 1)
}

function lineColGo(
  source: String,
  offset: Int,
  i: Int,
  line: Int,
  col: Int,
): LineCol {
  // Prefer expression-style control flow. Block-level `return` emits a true
  // LLVM `ret` under selfhost (fnDone); this path stays expression-only.
  return if (!(i < offset)) {
    produce LineCol(line: line, col: col)
  } else {
    let n = string.length(of: source)
    produce if (!(i < n)) {
      produce LineCol(line: line, col: col)
    } else {
      let ch = util.charAt(s: source, i: i)
      let i2 = match i + 1 {
        Ok(v) => v,
        Err(_) => n,
      }
      let i3 = if (i2 > i) {
        produce i2
      } else {
        produce n
      }
      produce if (ch == "\n") {
        let line2 = match line + 1 {
          Ok(v) => v,
          Err(_) => line,
        }
        produce lineColGo(
          source: source,
          offset: offset,
          i: i3,
          line: line2,
          col: 1,
        )
      } else {
        let col2 = match col + 1 {
          Ok(v) => v,
          Err(_) => col,
        }
        produce lineColGo(
          source: source,
          offset: offset,
          i: i3,
          line: line,
          col: col2,
        )
      }
    }
  }
}

export function render(path: String, source: String, d: Diagnostic): String {
  let lc = lineCol(source: source, offset: d.span.start)
  let head = path + ":" + util.intToString(n: lc.line) + ":"
    + util.intToString(n: lc.col) + ": error[" + d.code + "]: " + d.message
  return match d.hint {
    None => head,
    Some(h) => head + "\n  help: " + h,
  }
}

export function renderAll(
  path: String,
  source: String,
  diags: List<Diagnostic>,
): String {
  return renderAllGo(path: path, source: source, diags: diags, acc: "")
}

function renderAllGo(
  path: String,
  source: String,
  diags: List<Diagnostic>,
  acc: String,
): String {
  return match diags {
    [] => acc,
    [d, ...rest] => {
      // Prefer if over ternary — selfhost LLVM ternary emit has been a crash source
      // when rendering diagnostics under gen2+.
      let piece = render(path: path, source: source, d: d)
      let next = if (acc == "") {
        produce piece
      } else {
        produce acc + "\n" + piece
      }
      produce renderAllGo(path: path, source: source, diags: rest, acc: next)
    },
  }
}
