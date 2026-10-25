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
  // Clamp offset to source length first so a bad span cannot scan past the end.
  let n = string.length(of: source)
  let off = if (offset < 0) {
    produce 0
  } else if (offset < n) {
    produce offset
  } else {
    produce n
  }
  let scanned = scanLines(source: source, from: 0, to: off)
  return LineCol(
    line: exact(value: scanned.newlines + 1),
    col: exact(value: scanned.trailing + 1),
  )
}

/// Newlines in a source range and the code points after the last one (the
/// whole range when it has none), so adjacent ranges combine associatively.
type LineScan = LineScan(newlines: Int, trailing: Int)

/// Scan by halving the range: stack depth is O(log n) however late the
/// offset is, unlike one frame per code point.
function scanLines(source: String, from: Int, to: Int): LineScan {
  let width = exact(value: to - from)
  return if (width == 0) {
    produce LineScan(newlines: 0, trailing: 0)
  } else if (width == 1) {
    produce if (util.charAt(s: source, i: from) == "\n") {
      produce LineScan(newlines: 1, trailing: 0)
    } else {
      produce LineScan(newlines: 0, trailing: 1)
    }
  } else {
    let middle = exact(value: from + exact(value: width / 2))
    let head = scanLines(source: source, from: from, to: middle)
    let rest = scanLines(source: source, from: middle, to: to)
    produce if (rest.newlines > 0) {
      produce LineScan(
        newlines: exact(value: head.newlines + rest.newlines),
        trailing: rest.trailing,
      )
    } else {
      produce LineScan(
        newlines: head.newlines,
        trailing: exact(value: head.trailing + rest.trailing),
      )
    }
  }
}

/// Positions are bounded by the source length, so arithmetic cannot overflow.
function exact(value: Result<Int, ArithError>): Int {
  return match value {
    Ok(v) => v,
    Err(_) => panic("diag: source position arithmetic overflow"),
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

/// Most diagnostics one report renders; the rest are counted, never dropped silently.
let renderBudget: Int = 20

export function renderAll(
  path: String,
  source: String,
  diags: List<Diagnostic>,
): String {
  let total = exact(value: list.length(of: diags))
  let shown = renderAllGo(
    path: path,
    source: source,
    diags: diags,
    budget: renderBudget,
    acc: "",
  )
  return if (total > renderBudget) {
    let omitted = exact(value: total - renderBudget)
    let noun = if (omitted == 1) {
      produce "error"
    } else {
      produce "errors"
    }
    produce shown + "\n... and " + util.intToString(n: omitted) + " more " + noun
      + "\n" + util.intToString(n: total) + " error(s)"
  } else {
    produce shown
  }
}

function renderAllGo(
  path: String,
  source: String,
  diags: List<Diagnostic>,
  budget: Int,
  acc: String,
): String {
  return if (budget == 0) {
    produce acc
  } else {
    produce match diags {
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
        produce renderAllGo(
          path: path,
          source: source,
          diags: rest,
          budget: exact(value: budget - 1),
          acc: next,
        )
      },
    }
  }
}
