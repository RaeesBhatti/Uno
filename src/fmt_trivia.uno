// Formatter trivia: line comments, literal spellings and canonical EOF.
//
// The AST formatter (fmt.uno) owns layout but sees no trivia. This pass
// aligns the significant tokens of the source with those of the formatted
// text. When both sequences are identical (newlines and commas excepted),
// every comment is re-attached to its anchor token, integer/float/template
// tokens keep their exact source spelling (R-M3-9), and the end of file is
// canonical (R-M3-3). When the sequences differ, or a comment cannot keep its
// anchor in the new layout, the pass reports `None` and the caller keeps the
// source text, so a comment is never moved, merged or lost.

import "uno:list"
import "uno:string"
import "file:./util.uno" as util
import { type Pred, Yes, No } from "file:./util.uno"
import "file:./lexer.uno" as lexer
import "file:./jsx.uno" as jsx
import { Expanded, ExpandFailed } from "file:./jsx.uno"
import {
  type Token, Token, type TokenKind,
  TkNewline, TkComma, TkLParen, TkRParen, TkEof, TkInt, TkFloat,
  TkTemplateHead, TkTemplateMiddle, TkTemplateTail, TkTemplateComplete, TkStr,
} from "file:./token.uno"

/// A line comment and the token it belongs to. `trailing` comments end the
/// line of the token before `anchor`; the others stand on their own line(s)
/// before the token at `anchor` (or after the last token when `anchor` is the
/// token count).
type Comment = Comment(text: String, anchor: Int, trailing: Pred)

type Edit = Edit(from: Int, to: Int, text: String)

type Significant = Significant(kind: TokenKind, start: Int, end: Int)

/// Merge trivia from `source` into `formatted`, or None to keep the source
/// because a comment could not keep its anchor.
export function restore(source: String, formatted: String): Option<String> {
  let sourceTokens = significant(tokens: lexer.lex(source: source).tokens, acc: [])
  let comments = commentsBetween(source: source, tokens: sourceTokens, previousEnd: contentStart(source: source), index: 0, acc: [])
  if (expandsJsx(source: source) == Yes) {
    // JSX token spans describe the expanded text, not the source.
    return match comments { [] => Some(canonicalEnd(source: source, text: formatted)), _ => None }
  }
  let base = if (trimEnd(text: formatted) == "") { produce "" } else { produce formatted }
  let formattedTokens = significant(tokens: lexer.lex(source: base).tokens, acc: [])
  if (sameKinds(left: sourceTokens, right: formattedTokens) == No) {
    // A formatter rewrite (for example a ternary) changed the token stream;
    // without comments its layout stands, otherwise the source is kept.
    return match comments { [] => Some(canonicalEnd(source: source, text: formatted)), _ => None }
  }
  let spellings = spellingEdits(source: source, formatted: base, left: sourceTokens, right: formattedTokens, acc: [])
  return match commentEdits(formatted: base, tokens: formattedTokens, comments: comments, acc: []) {
    None => None,
    Some(placed) => Some(canonicalEnd(source: source, text: applyEdits(text: base, edits: mergeEdits(left: spellings, right: placed, acc: []), at: 0, acc: ""))),
  }
}

/// R-M3-3: an empty source stays empty; whitespace-only becomes one LF;
/// content ends with one LF, plus one LF when the source ends with a blank line.
export function canonicalEnd(source: String, text: String): String {
  if (source == "") {
    return ""
  }
  let body = trimTrailingLines(text: text)
  if (body == "") {
    return "\n"
  }
  return if (endsWithBlankLine(source: source) == Yes) { produce body + "\n\n" } else { produce body + "\n" }
}

function expandsJsx(source: String): Pred {
  return match jsx.expand(source: source) {
    Expanded(source: expanded) => if (expanded == source) { produce No } else { produce Yes },
    ExpandFailed(at: _, message: _) => Yes,
  }
}

function contentStart(source: String): Int {
  return if (string.length(of: source) > 0 && util.charAt(s: source, i: 0) == "\u{FEFF}") { produce 1 } else { produce 0 }
}

function significant(tokens: List<Token>, acc: List<Significant>): List<Significant> {
  return match tokens {
    [] => list.reverse(of: acc),
    [token, ...rest] => significant(tokens: rest, acc: match token.kind {
      // Layout tokens: the formatter owns newlines, separators and grouping.
      TkNewline | TkComma | TkLParen | TkRParen | TkEof => acc,
      kind => list.prepend(item: Significant(kind: kind, start: token.span.start, end: token.span.end), onto: acc),
    }),
  }
}

function sameKinds(left: List<Significant>, right: List<Significant>): Pred {
  return match left {
    [] => match right { [] => Yes, _ => No },
    [a, ...lefts] => match right {
      [] => No,
      [b, ...rights] => if (kindsAlign(source: a.kind, formatted: b.kind) == Yes) { produce sameKinds(left: lefts, right: rights) } else { produce No },
    },
  }
}

/// The AST prints an interpolation-free template as an ordinary string with
/// the same cooked value; the source spelling is restored below.
function kindsAlign(source: TokenKind, formatted: TokenKind): Pred {
  if (source == formatted) {
    return Yes
  }
  return match source {
    TkTemplateComplete(cooked) => match formatted {
      TkStr(value) => if (value == cooked) { produce Yes } else { produce No },
      _ => No,
    },
    _ => No,
  }
}

/// Comments in the gap before each token (and after the last one).
function commentsBetween(source: String, tokens: List<Significant>, previousEnd: Int, index: Int, acc: List<Comment>): List<Comment> {
  return match tokens {
    [] => list.reverse(of: gapComments(source: source, from: previousEnd, to: string.length(of: source), anchor: index, sawNewline: index == 0 ? Yes : No, acc: acc)),
    [token, ...rest] => commentsBetween(
      source: source,
      tokens: rest,
      previousEnd: token.end,
      index: next(index: index),
      acc: gapComments(source: source, from: previousEnd, to: token.start, anchor: index, sawNewline: index == 0 ? Yes : No, acc: acc),
    ),
  }
}

/// Scan a gap of whitespace, commas and line comments. Strings and templates
/// are tokens, so `//` in a gap always starts a comment.
function gapComments(source: String, from: Int, to: Int, anchor: Int, sawNewline: Pred, acc: List<Comment>): List<Comment> {
  if (from >= to) {
    return acc
  }
  let ch = util.charAt(s: source, i: from)
  if (ch == "\n") {
    return gapComments(source: source, from: next(index: from), to: to, anchor: anchor, sawNewline: Yes, acc: acc)
  }
  if (ch == "/" && next(index: from) < to && util.charAt(s: source, i: next(index: from)) == "/") {
    let end = lineEnd(source: source, at: from, limit: to)
    let text = stripCarriageReturn(text: string.slice(of: source, from: from, to: end))
    return gapComments(source: source, from: end, to: to, anchor: anchor, sawNewline: sawNewline, acc: list.prepend(
      item: Comment(text: text, anchor: anchor, trailing: if (sawNewline == Yes) { produce No } else { produce Yes }),
      onto: acc,
    ))
  }
  return gapComments(source: source, from: next(index: from), to: to, anchor: anchor, sawNewline: sawNewline, acc: acc)
}

function lineEnd(source: String, at: Int, limit: Int): Int {
  if (at >= limit || util.charAt(s: source, i: at) == "\n") {
    return at
  }
  return lineEnd(source: source, at: next(index: at), limit: limit)
}

function stripCarriageReturn(text: String): String {
  return if (util.endsWith(s: text, suffix: "\u{D}") == Yes) {
    produce string.slice(of: text, from: 0, to: previous(index: string.length(of: text)))
  } else {
    produce text
  }
}

/// Literal carriers keep their source spelling; the formatter only knows values.
function spellingEdits(source: String, formatted: String, left: List<Significant>, right: List<Significant>, acc: List<Edit>): List<Edit> {
  return match left {
    [] => list.reverse(of: acc),
    [a, ...lefts] => match right {
      [] => list.reverse(of: acc),
      [b, ...rights] => {
        let original = string.slice(of: source, from: a.start, to: a.end)
        let written = string.slice(of: formatted, from: b.start, to: b.end)
        produce spellingEdits(source: source, formatted: formatted, left: lefts, right: rights, acc: if (keepsSpelling(kind: a.kind) == Yes && original != written) {
          produce list.prepend(item: Edit(from: b.start, to: b.end, text: original), onto: acc)
        } else {
          produce acc
        })
      },
    },
  }
}

function keepsSpelling(kind: TokenKind): Pred {
  return match kind {
    TkInt(_) | TkFloat(_) | TkTemplateHead(_) | TkTemplateMiddle(_) | TkTemplateTail(_) | TkTemplateComplete(_) => Yes,
    _ => No,
  }
}

/// Place every comment at its anchor in the formatted layout, or None when
/// the layout does not keep the anchor at a line boundary.
function commentEdits(formatted: String, tokens: List<Significant>, comments: List<Comment>, acc: List<Edit>): Option<List<Edit>> {
  return match comments {
    [] => Some(list.reverse(of: acc)),
    [comment, ...rest] => match placeComment(formatted: formatted, tokens: tokens, comment: comment) {
      None => None,
      Some(edit) => commentEdits(formatted: formatted, tokens: tokens, comments: rest, acc: list.prepend(item: edit, onto: acc)),
    },
  }
}

function placeComment(formatted: String, tokens: List<Significant>, comment: Comment): Option<Edit> {
  return if (comment.trailing == Yes) {
    // Exactly one space before an end-of-line comment; only a separating
    // comma may follow the anchor token on its line.
    produce match tokenAt(tokens: tokens, index: previous(index: comment.anchor)) {
      None => None,
      Some(token) => {
        let end = afterComma(text: formatted, at: token.end)
        produce if (lineEnd(source: formatted, at: end, limit: string.length(of: formatted)) == end) {
          produce Some(Edit(from: end, to: end, text: " " + comment.text))
        } else {
          produce None
        }
      },
    }
  } else {
    produce match tokenAt(tokens: tokens, index: comment.anchor) {
      // Comments after the last token close the file.
      None => Some(Edit(from: string.length(of: formatted), to: string.length(of: formatted), text: comment.text + "\n")),
      Some(token) => {
        let start = lineStart(text: formatted, at: token.start)
        let indent = string.slice(of: formatted, from: start, to: token.start)
        produce if (isBlank(text: indent) == Yes) {
          produce Some(Edit(from: start, to: start, text: indent + comment.text + "\n"))
        } else {
          produce None
        }
      },
    }
  }
}

function afterComma(text: String, at: Int): Int {
  return if (at < string.length(of: text) && util.charAt(s: text, i: at) == ",") { produce next(index: at) } else { produce at }
}

function lineStart(text: String, at: Int): Int {
  if (at == 0 || util.charAt(s: text, i: previous(index: at)) == "\n") {
    return at
  }
  return lineStart(text: text, at: previous(index: at))
}

function isBlank(text: String): Pred {
  return if (trimEnd(text: text) == "") { produce Yes } else { produce No }
}

function tokenAt(tokens: List<Significant>, index: Int): Option<Significant> {
  if (index < 0) {
    return None
  }
  return match tokens {
    [] => None,
    [token, ...rest] => if (index == 0) { produce Some(token) } else { produce tokenAt(tokens: rest, index: previous(index: index)) },
  }
}

/// Both lists are ordered by position; insertions at one offset keep their order.
function mergeEdits(left: List<Edit>, right: List<Edit>, acc: List<Edit>): List<Edit> {
  return match left {
    [] => appendEdits(edits: right, acc: acc),
    [a, ...lefts] => match right {
      [] => appendEdits(edits: left, acc: acc),
      [b, ...rights] => if (b.from <= a.from) {
        produce mergeEdits(left: left, right: rights, acc: list.prepend(item: b, onto: acc))
      } else {
        produce mergeEdits(left: lefts, right: right, acc: list.prepend(item: a, onto: acc))
      },
    },
  }
}

function appendEdits(edits: List<Edit>, acc: List<Edit>): List<Edit> {
  return match edits {
    [] => list.reverse(of: acc),
    [edit, ...rest] => appendEdits(edits: rest, acc: list.prepend(item: edit, onto: acc)),
  }
}

function applyEdits(text: String, edits: List<Edit>, at: Int, acc: String): String {
  return match edits {
    [] => acc + string.slice(of: text, from: at, to: string.length(of: text)),
    [edit, ...rest] => applyEdits(text: text, edits: rest, at: edit.to, acc: acc + string.slice(of: text, from: at, to: edit.from) + edit.text),
  }
}

/// Remove trailing line breaks and whitespace-only final lines. Spaces that end
/// a content line (a comment payload) are preserved (R-M3-9).
function trimTrailingLines(text: String): String {
  let n = string.length(of: text)
  if (n == 0) {
    return text
  }
  let last = util.charAt(s: text, i: previous(index: n))
  if (last == "\n" || last == "\u{D}") {
    return trimTrailingLines(text: string.slice(of: text, from: 0, to: previous(index: n)))
  }
  let start = lineStart(text: text, at: n)
  if (isBlank(text: string.slice(of: text, from: start, to: n)) == Yes) {
    return trimTrailingLines(text: string.slice(of: text, from: 0, to: start))
  }
  return text
}

function trimEnd(text: String): String {
  let n = string.length(of: text)
  if (n == 0) {
    return text
  }
  let last = util.charAt(s: text, i: previous(index: n))
  if (last == " " || last == "\t" || last == "\n" || last == "\u{D}" || last == "\u{FEFF}") {
    return trimEnd(text: string.slice(of: text, from: 0, to: previous(index: n)))
  }
  return text
}

/// Whether the source's content is followed by at least one empty line.
function endsWithBlankLine(source: String): Pred {
  let trimmed = trimSpaces(text: source)
  if (util.endsWith(s: trimmed, suffix: "\n") == No) {
    return No
  }
  let beforeLast = trimSpaces(text: string.slice(of: trimmed, from: 0, to: previous(index: string.length(of: trimmed))))
  return util.endsWith(s: beforeLast, suffix: "\n")
}

/// Remove trailing spaces, tabs and CRs (not LFs).
function trimSpaces(text: String): String {
  let n = string.length(of: text)
  if (n == 0) {
    return text
  }
  let last = util.charAt(s: text, i: previous(index: n))
  if (last == " " || last == "\t" || last == "\u{D}") {
    return trimSpaces(text: string.slice(of: text, from: 0, to: previous(index: n)))
  }
  return text
}

function next(index: Int): Int {
  return match index + 1 { Ok(value) => value, Err(_) => panic("formatter trivia index overflow") }
}

function previous(index: Int): Int {
  return match index - 1 { Ok(value) => value, Err(_) => panic("formatter trivia index underflow") }
}
