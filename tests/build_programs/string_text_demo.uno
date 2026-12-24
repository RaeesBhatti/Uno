// uno:string text utilities, uno:text/glob, uno:text/regex and uno:text/unicode.
// `main` prints one line per check and must print identical output on the
// POSIX and web targets; the `test` blocks run the same checks under
// `uno test`. Expected values for case mapping and normalization come from
// Node's Unicode 17.0 String.prototype.toUpperCase / normalize.

import "uno:time/date" as date
import "uno:int" as int
import "uno:list" as list
import "uno:log" as log
import "uno:string" as string
import {
  type StringError,
  type Emptiness,
  type Blankness,
  type AffixMatch,
  Empty,
  NonEmpty,
  Blank,
  NotBlank,
  AffixPresent,
  AffixAbsent,
  NegativeCount,
  ResultTooLong,
} from "uno:string"
import "uno:text/glob" as glob
import { Matched, NotMatched } from "uno:text/glob"
import "uno:text/regex" as regex
import { type Match, type Regex, Found, NotFound } from "uno:text/regex"
import "uno:text/unicode" as norm
import { type NormalForm, Normalized, NotNormalized } from "uno:text/unicode"

type Check = Check(name: String, actual: String, expected: String)

// Astral scalars at code-point indices 1 and 3; 5 code points in total.
let emojiText = "a\u{1f600}b\u{1f600}c"

export function main(): Int {
  let checks = allChecks(unused: 0)
  let failures = list.fold(
    over: checks,
    from: 0,
    with: (count: Int, check: Check) => {
      let passed = check.actual == check.expected
      log.info(message: if (passed) {
        produce "PASS " + check.name + " = " + check.actual
      } else {
        produce "FAIL " + check.name + " = " + check.actual + " (expected " + check.expected + ")"
      })
      produce if (passed) { produce count } else { produce increment(of: count) }
    },
  )
  log.info(message: "string_text_demo checks=" + int.toString(of: length(of: checks)) + " failures=" + int.toString(of: failures))
  return failures
}

function allChecks(unused: Int): List<Check> {
  return [
    stringChecks(emoji: emojiText),
    globChecks(unused: unused),
    regexChecks(unused: unused),
    normalizationChecks(asciiCopies: 100),
  ]
    |> list.fold(from: [], with: (all: List<Check>, group: List<Check>) => list.fold(
      over: group,
      from: all,
      with: (reversed: List<Check>, check: Check) => list.prepend(item: check, onto: reversed),
    ))
    |> list.reverse
}

function stringChecks(emoji: String): List<Check> {
  return [
    Check(name: "isEmpty empty", actual: emptiness(of: string.isEmpty(of: "")), expected: "Empty"),
    Check(name: "isEmpty space", actual: emptiness(of: string.isEmpty(of: " ")), expected: "NonEmpty"),
    Check(name: "isBlank empty", actual: blankness(of: string.isBlank(of: "")), expected: "Blank"),
    Check(name: "isBlank unicode spaces", actual: blankness(of: string.isBlank(of: " \t\n\u{b}\u{c}\u{d}\u{85}\u{a0}\u{2003}\u{2028}\u{3000}")), expected: "Blank"),
    Check(name: "isBlank text", actual: blankness(of: string.isBlank(of: " x ")), expected: "NotBlank"),
    Check(name: "isBlank BOM", actual: blankness(of: string.isBlank(of: "\u{feff}")), expected: "NotBlank"),
    Check(name: "startsWith", actual: affix(of: string.startsWith(of: "h\u{e9}llo", prefix: "h\u{e9}")), expected: "AffixPresent"),
    Check(name: "startsWith longer prefix", actual: affix(of: string.startsWith(of: "h\u{e9}", prefix: "h\u{e9}llo")), expected: "AffixAbsent"),
    Check(name: "startsWith empty prefix", actual: affix(of: string.startsWith(of: "x", prefix: "")), expected: "AffixPresent"),
    Check(name: "startsWith partial scalar", actual: affix(of: string.startsWith(of: "\u{e9}", prefix: "e")), expected: "AffixAbsent"),
    Check(name: "endsWith astral", actual: affix(of: string.endsWith(of: "na\u{ef}ve\u{1f600}", suffix: "\u{1f600}")), expected: "AffixPresent"),
    Check(name: "endsWith miss", actual: affix(of: string.endsWith(of: "file.tar", suffix: ".gz")), expected: "AffixAbsent"),
    Check(name: "stripPrefix", actual: optionText(of: string.stripPrefix(of: "prefix-body", prefix: "prefix-")), expected: "Some(\"body\")"),
    Check(name: "stripPrefix miss", actual: optionText(of: string.stripPrefix(of: "abc", prefix: "x")), expected: "None"),
    Check(name: "stripSuffix", actual: optionText(of: string.stripSuffix(of: "file.tar.gz", suffix: ".gz")), expected: "Some(\"file.tar\")"),
    Check(name: "stripSuffix whole", actual: optionText(of: string.stripSuffix(of: "\u{e9}", suffix: "\u{e9}")), expected: "Some(\"\")"),
    Check(name: "indexOf", actual: optionInt(of: string.indexOf(of: emoji, needle: "\u{1f600}", from: 0)), expected: "Some(1)"),
    Check(name: "indexOf from", actual: optionInt(of: string.indexOf(of: emoji, needle: "\u{1f600}", from: 2)), expected: "Some(3)"),
    Check(name: "indexOf past last", actual: optionInt(of: string.indexOf(of: emoji, needle: "\u{1f600}", from: 4)), expected: "None"),
    Check(name: "indexOf negative from", actual: optionInt(of: string.indexOf(of: emoji, needle: "b", from: -5)), expected: "Some(2)"),
    Check(name: "indexOf empty needle clamps", actual: optionInt(of: string.indexOf(of: emoji, needle: "", from: 99)), expected: "Some(5)"),
    Check(name: "indexOf empty needle negative", actual: optionInt(of: string.indexOf(of: emoji, needle: "", from: -1)), expected: "Some(0)"),
    Check(name: "indexOf far from", actual: optionInt(of: string.indexOf(of: emoji, needle: "c", from: 99)), expected: "None"),
    Check(name: "lastIndexOf", actual: optionInt(of: string.lastIndexOf(of: emoji, needle: "\u{1f600}")), expected: "Some(3)"),
    Check(name: "lastIndexOf overlapping", actual: optionInt(of: string.lastIndexOf(of: "aaaa", needle: "aa")), expected: "Some(2)"),
    Check(name: "lastIndexOf empty needle", actual: optionInt(of: string.lastIndexOf(of: "\u{e9}t\u{e9}", needle: "")), expected: "Some(3)"),
    Check(name: "lastIndexOf miss", actual: optionInt(of: string.lastIndexOf(of: "abc", needle: "d")), expected: "None"),
    Check(name: "trim", actual: quote(of: string.trim(of: "  \t h\u{e9}llo w\u{f6}rld \n\u{3000}\u{85}")), expected: "\"h\u{e9}llo w\u{f6}rld\""),
    Check(name: "trimStart", actual: quote(of: string.trimStart(of: "\u{2028} x ")), expected: "\"x \""),
    Check(name: "trimEnd", actual: quote(of: string.trimEnd(of: " x\u{a0}\u{d}\n")), expected: "\" x\""),
    Check(name: "trim keeps BOM", actual: quote(of: string.trim(of: " \u{feff}x ")), expected: "\"\u{feff}x\""),
    Check(name: "trim all space", actual: quote(of: string.trim(of: " \t ")), expected: "\"\""),
    Check(name: "split keeps empty", actual: strings(of: string.split(of: ",a,,b,", separator: ",")), expected: "[\"\", \"a\", \"\", \"b\", \"\"]"),
    Check(name: "split empty separator", actual: strings(of: string.split(of: "h\u{1f600}\u{e9}", separator: "")), expected: "[\"h\", \"\u{1f600}\", \"\u{e9}\"]"),
    Check(name: "split empty both", actual: strings(of: string.split(of: "", separator: "")), expected: "[]"),
    Check(name: "split empty text", actual: strings(of: string.split(of: "", separator: ",")), expected: "[\"\"]"),
    Check(name: "split multi", actual: strings(of: string.split(of: "a--b---c", separator: "--")), expected: "[\"a\", \"b\", \"-c\"]"),
    Check(name: "lines", actual: strings(of: string.lines(of: "a\u{d}\nb\n\nc\u{d}d\n")), expected: "[\"a\", \"b\", \"\", \"c\\rd\"]"),
    Check(name: "lines trailing cr", actual: strings(of: string.lines(of: "x\nlast\u{d}")), expected: "[\"x\", \"last\\r\"]"),
    Check(name: "lines empty", actual: strings(of: string.lines(of: "")), expected: "[]"),
    Check(name: "lines newline", actual: strings(of: string.lines(of: "\n")), expected: "[\"\"]"),
    Check(name: "join", actual: quote(of: string.join(items: ["a", "\u{e9}", "c"], separator: ", ")), expected: "\"a, \u{e9}, c\""),
    Check(name: "join empty", actual: quote(of: string.join(items: [], separator: ",")), expected: "\"\""),
    Check(name: "replace first", actual: string.replace(of: "aXbXc", target: "X", with: "-"), expected: "a-bXc"),
    Check(name: "replace empty target", actual: string.replace(of: "abc", target: "", with: "^"), expected: "^abc"),
    Check(name: "replace miss", actual: string.replace(of: "abc", target: "z", with: "!"), expected: "abc"),
    Check(name: "replace dollar literal", actual: string.replace(of: "a.b", target: ".", with: "$&$1"), expected: "a$&$1b"),
    Check(name: "replaceAll", actual: string.replaceAll(of: "aXbXc", target: "X", with: "--"), expected: "a--b--c"),
    Check(name: "replaceAll non-overlapping", actual: string.replaceAll(of: "aaa", target: "aa", with: "b"), expected: "ba"),
    Check(name: "replaceAll empty target", actual: string.replaceAll(of: "a\u{1f600}b", target: "", with: "-"), expected: "-a-\u{1f600}-b-"),
    Check(name: "replaceAll empty both", actual: string.replaceAll(of: "", target: "", with: "-"), expected: "-"),
    Check(name: "repeat", actual: repeated(of: string.repeat(of: "ab", count: 3)), expected: "Ok(\"ababab\")"),
    Check(name: "repeat zero", actual: repeated(of: string.repeat(of: "ab", count: 0)), expected: "Ok(\"\")"),
    Check(name: "repeat negative", actual: repeated(of: string.repeat(of: "ab", count: -1)), expected: "Err(NegativeCount)"),
    Check(name: "repeat too long", actual: repeated(of: string.repeat(of: "ab", count: 100000000)), expected: "Err(ResultTooLong)"),
    Check(name: "repeat overflow", actual: repeated(of: string.repeat(of: "abc", count: 4503599627370496)), expected: "Err(ResultTooLong)"),
    Check(name: "repeat empty huge", actual: repeated(of: string.repeat(of: "", count: 9007199254740991)), expected: "Ok(\"\")"),
    Check(name: "padStart", actual: repeated(of: string.padStart(of: "7", length: 3, with: "0")), expected: "Ok(\"007\")"),
    Check(name: "padStart long enough", actual: repeated(of: string.padStart(of: "abc", length: 2, with: "x")), expected: "Ok(\"abc\")"),
    Check(name: "padStart cut by code point", actual: repeated(of: string.padStart(of: "5", length: 6, with: "\u{e9}\u{1f600}")), expected: "Ok(\"\u{e9}\u{1f600}\u{e9}\u{1f600}\u{e9}5\")"),
    Check(name: "padStart empty fill", actual: repeated(of: string.padStart(of: "x", length: 5, with: "")), expected: "Ok(\"x\")"),
    Check(name: "padEnd", actual: repeated(of: string.padEnd(of: "x", length: 4, with: "ab")), expected: "Ok(\"xaba\")"),
    Check(name: "chars", actual: strings(of: string.chars(of: "a\u{e9}\u{1f600}e\u{301}")), expected: "[\"a\", \"\u{e9}\", \"\u{1f600}\", \"e\", \"\u{301}\"]"),
    Check(name: "codePoints round trip", actual: match string.fromCodePoints(of: string.codePoints(of: "x\u{1f600}\u{e9}")) | Ok(text) => text | Err(_) => "out of range", expected: "x\u{1f600}\u{e9}"),
    Check(name: "codePoints values", actual: ints(of: string.codePoints(of: "A\u{e9}\u{1f600}")), expected: "[65, 233, 128512]"),
    Check(name: "toUpperCase", actual: string.toUpperCase(of: "stra\u{df}e \u{fb03} \u{149} \u{390} \u{1c6} \u{1c5} \u{1fb3} i\u{307} \u{131} \u{10428} \u{fb13} \u{e9}\u{c9} abc"), expected: "STRASSE FFI \u{2bc}N \u{399}\u{308}\u{301} \u{1c4} \u{1c4} \u{391}\u{399} I\u{307} I \u{10400} \u{544}\u{546} \u{c9}\u{c9} ABC"),
    Check(name: "toUpperCase ascii", actual: string.toUpperCase(of: "Hello, World! 123 {z}"), expected: "HELLO, WORLD! 123 {Z}"),
    Check(name: "toLowerCase final sigma", actual: string.toLowerCase(of: "\u{391}\u{3a3} \u{39f}\u{394}\u{39f}\u{3a3}"), expected: "\u{3b1}\u{3c2} \u{3bf}\u{3b4}\u{3bf}\u{3c2}"),
    Check(name: "length", actual: int.toString(of: string.length(of: "e\u{301}\u{1f600}")), expected: "3"),
  ]
}

function globChecks(unused: Int): List<Check> {
  let functional = [
    Check(name: "glob unclosed class", actual: globError(pattern: "[abc"), expected: "unclosed character class starting at index 0"),
    Check(name: "glob empty class", actual: globError(pattern: "x[]"), expected: "unclosed character class starting at index 1"),
    Check(name: "glob trailing backslash", actual: globError(pattern: "ab\\"), expected: "trailing unescaped backslash at index 2"),
    Check(name: "glob inverted range", actual: globError(pattern: "[z-a]"), expected: "inverted range z-a in character class at index 0"),
    Check(name: "glob valid pattern", actual: globError(pattern: "src/**/*.uno"), expected: "compiled"),
    Check(name: "glob star", actual: globMatch(pattern: "*.txt", text: "notes.txt"), expected: "Matched"),
    Check(name: "glob star crosses slash in plain mode", actual: globMatch(pattern: "*.txt", text: "dir/notes.txt"), expected: "Matched"),
    Check(name: "glob star suffix miss", actual: globMatch(pattern: "*.txt", text: "notes.txt.bak"), expected: "NotMatched"),
    Check(name: "glob question astral", actual: globMatch(pattern: "a?c", text: "a\u{1f600}c"), expected: "Matched"),
    Check(name: "glob question needs one", actual: globMatch(pattern: "a?c", text: "ac"), expected: "NotMatched"),
    Check(name: "glob class range", actual: globMatch(pattern: "[a-c]x", text: "bx"), expected: "Matched"),
    Check(name: "glob class bang", actual: globMatch(pattern: "[!a-c]x", text: "bx"), expected: "NotMatched"),
    Check(name: "glob class caret", actual: globMatch(pattern: "[^a-c]x", text: "dx"), expected: "Matched"),
    Check(name: "glob class literal bracket", actual: globMatch(pattern: "[]]", text: "]"), expected: "Matched"),
    Check(name: "glob class trailing dash", actual: globMatch(pattern: "[a-]", text: "-"), expected: "Matched"),
    Check(name: "glob escaped star", actual: globMatch(pattern: "\\*lit", text: "*lit"), expected: "Matched"),
    Check(name: "glob escaped star literal only", actual: globMatch(pattern: "\\*lit", text: "xlit"), expected: "NotMatched"),
    Check(name: "glob empty", actual: globMatch(pattern: "", text: ""), expected: "Matched"),
    Check(name: "glob empty miss", actual: globMatch(pattern: "", text: "a"), expected: "NotMatched"),
    Check(name: "glob star empty", actual: globMatch(pattern: "*", text: ""), expected: "Matched"),
    Check(name: "path star stays in segment", actual: globPath(pattern: "*.txt", path: "a/b.txt"), expected: "NotMatched"),
    Check(name: "path globstar deep", actual: globPath(pattern: "**/*.txt", path: "a/b/c.txt"), expected: "Matched"),
    Check(name: "path globstar zero segments", actual: globPath(pattern: "**/*.txt", path: "c.txt"), expected: "Matched"),
    Check(name: "path globstar middle zero", actual: globPath(pattern: "src/**/test_*.uno", path: "src/test_x.uno"), expected: "Matched"),
    Check(name: "path globstar middle many", actual: globPath(pattern: "src/**/test_*.uno", path: "src/a/b/test_x.uno"), expected: "Matched"),
    Check(name: "path globstar middle miss", actual: globPath(pattern: "src/**/test_*.uno", path: "src/a/b/x.uno"), expected: "NotMatched"),
    Check(name: "path trailing globstar self", actual: globPath(pattern: "a/**", path: "a"), expected: "Matched"),
    Check(name: "path trailing globstar child", actual: globPath(pattern: "a/**", path: "a/b/c"), expected: "Matched"),
    Check(name: "path trailing globstar other", actual: globPath(pattern: "a/**", path: "b/c"), expected: "NotMatched"),
    Check(name: "path question not slash", actual: globPath(pattern: "a?b", path: "a/b"), expected: "NotMatched"),
    Check(name: "path class not slash", actual: globPath(pattern: "a[!x]b", path: "a/b"), expected: "NotMatched"),
    Check(name: "path star empty segment", actual: globPath(pattern: "a/*/c", path: "a//c"), expected: "Matched"),
    Check(name: "path absolute", actual: globPath(pattern: "/etc/*.conf", path: "/etc/app.conf"), expected: "Matched"),
    Check(name: "path empty vs /**", actual: globPath(pattern: "/**", path: ""), expected: "NotMatched"),
    Check(name: "path empty vs **/", actual: globPath(pattern: "**/", path: ""), expected: "NotMatched"),
    Check(name: "path empty vs /", actual: globPath(pattern: "/", path: ""), expected: "NotMatched"),
    Check(name: "path empty vs **", actual: globPath(pattern: "**", path: ""), expected: "Matched"),
    Check(name: "path empty vs *", actual: globPath(pattern: "*", path: ""), expected: "Matched"),
    Check(name: "path slash vs /**", actual: globPath(pattern: "/**", path: "/"), expected: "Matched"),
  ]
  let started = date.nowMs(unused: unused)
  let redos = globMatch(pattern: "a*a*a*a*a*a*a*a*b", text: repeatText(of: "a", count: 100))
  let elapsed = elapsedSince(started: started)
  let longStarted = date.nowMs(unused: unused)
  let longRedos = globMatch(pattern: "*a*a*a*a*a*a*a*a*c", text: repeatText(of: "a", count: 2000) + "b")
  let pathRedos = globPath(pattern: "**/**/**/**/**/**/x", path: repeatText(of: "a/", count: 100) + "y")
  let longElapsed = elapsedSince(started: longStarted)
  return list.fold(over: [
    Check(name: "glob ReDoS a*a*...b x100", actual: redos, expected: "NotMatched"),
    Check(name: "glob ReDoS under 500ms", actual: withinBudget(elapsed: elapsed), expected: "yes"),
    Check(name: "glob ReDoS *a*...*c x2000", actual: longRedos, expected: "NotMatched"),
    Check(name: "glob path ReDoS globstars x100", actual: pathRedos, expected: "NotMatched"),
    Check(name: "glob long ReDoS under 1s", actual: if (longElapsed < 1000) { produce "yes" } else { produce "no" }, expected: "yes"),
  ], from: list.reverse(of: functional), with: (reversed: List<Check>, check: Check) => list.prepend(item: check, onto: reversed))
    |> list.reverse
}

function regexChecks(unused: Int): List<Check> {
  // Functional checks run first, so the timed searches below measure the
  // engine rather than first-call start-up on the web target.
  let functional = [
    Check(name: "regex groups", actual: find(pattern: "a(b|c)*d", text: "xxabcbdyy"), expected: "2..7 \"abcbd\" [Some(\"b\")]"),
    Check(name: "regex optional group unset", actual: find(pattern: "(\\d+)-(\\d+)?", text: "x 5-"), expected: "2..4 \"5-\" [Some(\"5\"), None]"),
    Check(name: "regex leftmost-first alternation", actual: find(pattern: "(a|ab)(c|bcd)(d*)", text: "abcd"), expected: "0..4 \"abcd\" [Some(\"a\"), Some(\"bcd\"), Some(\"\")]"),
    Check(name: "regex non-capturing", actual: find(pattern: "(?:ab){2}(c)", text: "zababc"), expected: "1..6 \"ababc\" [Some(\"c\")]"),
    Check(name: "regex lazy star", actual: find(pattern: "<.*?>", text: "<a><b>"), expected: "0..3 \"<a>\" []"),
    Check(name: "regex greedy star", actual: find(pattern: "<.*>", text: "<a><b>"), expected: "0..6 \"<a><b>\" []"),
    Check(name: "regex lazy plus", actual: find(pattern: "a+?", text: "aaa"), expected: "0..1 \"a\" []"),
    Check(name: "regex lazy optional", actual: find(pattern: "(a??)(a*)", text: "aa"), expected: "0..2 \"aa\" [Some(\"\"), Some(\"aa\")]"),
    Check(name: "regex bounded", actual: findAll(pattern: "x{2,3}", text: "xxxxxxx"), expected: "[0..3 \"xxx\" [], 3..6 \"xxx\" []]"),
    Check(name: "regex bounded lazy", actual: find(pattern: "x{2,}?", text: "xxxx"), expected: "0..2 \"xx\" []"),
    Check(name: "regex exact count", actual: find(pattern: "^\\d{3}$", text: "123"), expected: "0..3 \"123\" []"),
    Check(name: "regex anchors miss trailing newline", actual: isMatch(pattern: "^abc$", text: "abc\n"), expected: "NotFound"),
    Check(name: "regex anchors", actual: isMatch(pattern: "^abc$", text: "abc"), expected: "Found"),
    Check(name: "regex dot not newline", actual: isMatch(pattern: "a.b", text: "a\nb"), expected: "NotFound"),
    Check(name: "regex dot astral", actual: find(pattern: "\u{1f600}.\u{e9}", text: "a\u{1f600}\u{1f601}\u{e9}"), expected: "1..4 \"\u{1f600}\u{1f601}\u{e9}\" []"),
    Check(name: "regex astral class range", actual: find(pattern: "[\u{1f600}-\u{1f602}]+", text: "x\u{1f601}\u{1f602}\u{1f603}"), expected: "1..3 \"\u{1f601}\u{1f602}\" []"),
    Check(name: "regex word ascii only", actual: isMatch(pattern: "^\\w+$", text: "h\u{e9}llo"), expected: "NotFound"),
    Check(name: "regex class escapes", actual: find(pattern: "[\\d\\s.\\]-]+", text: "ab1 2.]-x"), expected: "2..8 \"1 2.]-\" []"),
    Check(name: "regex negated class", actual: find(pattern: "[^a-c\\d]+", text: "ab1xyz"), expected: "3..6 \"xyz\" []"),
    Check(name: "regex negated escapes", actual: find(pattern: "\\W\\D\\S", text: "a1 !xb"), expected: "2..5 \" !x\" []"),
    Check(name: "regex escapes", actual: find(pattern: "\\t\\.\\\\\\n", text: "x\t.\\\ny"), expected: "1..5 \"\\t.\\\\\\n\" []"),
    Check(name: "regex literal brace", actual: find(pattern: "a{,2}", text: "a{,2}"), expected: "0..5 \"a{,2}\" []"),
    Check(name: "regex findAll empty matches", actual: findAll(pattern: "a*", text: "baaa"), expected: "[0..0 \"\" [], 1..4 \"aaa\" [], 4..4 \"\" []]"),
    Check(name: "regex findAll empty pattern", actual: findAll(pattern: "", text: "a\u{e9}"), expected: "[0..0 \"\" [], 1..1 \"\" [], 2..2 \"\" []]"),
    Check(name: "regex findAll end anchor", actual: findAll(pattern: "$", text: "ab"), expected: "[2..2 \"\" []]"),
    Check(name: "regex findAll start anchor once", actual: findAll(pattern: "^a", text: "aaa"), expected: "[0..1 \"a\" []]"),
    Check(name: "regex replace first", actual: replace(pattern: "\\d+", text: "a12b345", with: "#"), expected: "a#b345"),
    Check(name: "regex replace literal dollar", actual: replace(pattern: "(b)", text: "abc", with: "$1"), expected: "a$1c"),
    Check(name: "regex replaceAll", actual: replaceAll(pattern: "\\s*,\\s*", text: "a , b,c", with: ";"), expected: "a;b;c"),
    Check(name: "regex replaceAll empty matches", actual: replaceAll(pattern: "x*", text: "abc", with: "-"), expected: "-a-b-c-"),
    Check(name: "regex split", actual: split(pattern: "\\s*,\\s*", text: "a , b,c"), expected: "[\"a\", \"b\", \"c\"]"),
    Check(name: "regex split edges", actual: split(pattern: ",", text: ",a,,b,"), expected: "[\"\", \"a\", \"\", \"b\", \"\"]"),
    Check(name: "regex split empty matches", actual: split(pattern: "x*", text: "axbc"), expected: "[\"a\", \"b\", \"c\"]"),
    Check(name: "regex split empty text matching", actual: split(pattern: "x*", text: ""), expected: "[]"),
    Check(name: "regex split empty text", actual: split(pattern: "x", text: ""), expected: "[\"\"]"),
    Check(name: "regex BOM match", actual: findAll(pattern: "(.)", text: "a\u{feff}b"), expected: "[0..1 \"a\" [Some(\"a\")], 1..2 \"\u{feff}\" [Some(\"\u{feff}\")], 2..3 \"b\" [Some(\"b\")]]"),
    Check(name: "regex BOM run", actual: find(pattern: "\u{feff}+", text: "a\u{feff}\u{feff}b"), expected: "1..3 \"\u{feff}\u{feff}\" []"),
    Check(name: "regex BOM split", actual: split(pattern: "x", text: "x\u{feff}abc"), expected: "[\"\", \"\u{feff}abc\"]"),
    Check(name: "regex BOM replace", actual: replace(pattern: "b", text: "\u{feff}ab", with: "-"), expected: "\u{feff}a-"),
    Check(name: "regex BOM replaceAll", actual: replaceAll(pattern: "x", text: "\u{feff}x\u{feff}", with: "y"), expected: "\u{feff}y\u{feff}"),
    Check(name: "regex big count compiles", actual: regexError(pattern: "\\w{1000}"), expected: "compiled"),
    Check(name: "regex count cap", actual: regexError(pattern: "a{999999999}"), expected: "repetition count above 1000 at index 1"),
    Check(name: "regex count 1001", actual: regexError(pattern: "a{1,1001}"), expected: "repetition count above 1000 at index 1"),
    Check(name: "regex program cap", actual: regexError(pattern: "(a{1000}){1000}"), expected: "pattern compiles to more than 20000 instructions"),
    Check(name: "regex inverted count", actual: regexError(pattern: "x{3,2}"), expected: "repetition range with max below min at index 1"),
    Check(name: "regex unclosed group", actual: regexError(pattern: "(a"), expected: "missing ) for group at index 0"),
    Check(name: "regex unmatched paren", actual: regexError(pattern: "a)"), expected: "unmatched ) at index 1"),
    Check(name: "regex unclosed class", actual: regexError(pattern: "[a"), expected: "missing ] for character class at index 0"),
    Check(name: "regex inverted range", actual: regexError(pattern: "[z-a]"), expected: "inverted range z-a in character class at index 0"),
    Check(name: "regex nested repetition", actual: regexError(pattern: "a**"), expected: "nested repetition operator at index 2"),
    Check(name: "regex missing operand", actual: regexError(pattern: "*a"), expected: "repetition operator without operand at index 0"),
    Check(name: "regex invalid escape", actual: regexError(pattern: "\\q"), expected: "invalid escape \\q at index 0"),
    Check(name: "regex trailing backslash", actual: regexError(pattern: "a\\"), expected: "trailing backslash at index 1"),
    Check(name: "regex named group unsupported", actual: regexError(pattern: "(?<n>a)"), expected: "unsupported group syntax (? at index 0"),
    Check(name: "regex leading count", actual: regexError(pattern: "{2}"), expected: "repetition operator without operand at index 0"),
    Check(name: "regex leading inverted count", actual: regexError(pattern: "{2,1}"), expected: "repetition operator without operand at index 0"),
    Check(name: "regex leading huge count", actual: regexError(pattern: "a|{1001}"), expected: "repetition operator without operand at index 2"),
    Check(name: "regex leading literal brace", actual: find(pattern: "{,2}", text: "x{,2}"), expected: "1..5 \"{,2}\" []"),
    Check(name: "regex nested zero-size repeat", actual: regexError(pattern: "(?:(?:(?:a{0}){1000}){1000}){1000}"), expected: "compiled"),
    Check(name: "regex nested zero-size repeat matches empty", actual: find(pattern: "x(?:(?:(?:a{0}){1000}){1000}){1000}y", text: "xy"), expected: "0..2 \"xy\" []"),
    Check(name: "regex class ranges within budget", actual: regexError(pattern: separatedClass(count: 128) + "{128}"), expected: "compiled"),
    Check(name: "regex class ranges count toward budget", actual: regexError(pattern: separatedClass(count: 128) + "{160}"), expected: "pattern compiles to more than 20000 instructions"),
    Check(name: "regex nesting cap", actual: regexError(pattern: repeatText(of: "(", count: 201) + "a" + repeatText(of: ")", count: 201)), expected: "groups nested deeper than 200 at index 200"),
  ]
  let started = date.nowMs(unused: unused)
  let nested = find(pattern: "(a+)+b", text: repeatText(of: "a", count: 100))
  let elapsed = elapsedSince(started: started)
  let longStarted = date.nowMs(unused: unused)
  let alternation = find(pattern: "(a|a)*(a*)*b", text: repeatText(of: "a", count: 1000))
  let longElapsed = elapsedSince(started: longStarted)
  let splitStarted = date.nowMs(unused: unused)
  let pieces = withRegex(pattern: ",", use: (compiled: Regex) => int.toString(of: match list.length(of: regex.split(regex: compiled, text: repeatText(of: ",", count: 4000))) { Ok(value) => value, Err(_) => -1 }))
  let splitElapsed = elapsedSince(started: splitStarted)
  return list.fold(over: [
    Check(name: "regex split 4000 separators", actual: pieces, expected: "4001"),
    Check(name: "regex split 4000 separators under 2s", actual: if (splitElapsed < 2000) { produce "yes" } else { produce "no" }, expected: "yes"),
    Check(name: "regex ReDoS (a+)+b x100", actual: nested, expected: "None"),
    Check(name: "regex ReDoS under 500ms", actual: withinBudget(elapsed: elapsed), expected: "yes"),
    Check(name: "regex ReDoS (a|a)*(a*)*b x1000", actual: alternation, expected: "None"),
    Check(name: "regex ReDoS x1000 under 1s", actual: if (longElapsed < 1000) { produce "yes" } else { produce "no" }, expected: "yes"),
  ], from: list.reverse(of: functional), with: (reversed: List<Check>, check: Check) => list.prepend(item: check, onto: reversed))
    |> list.reverse
}

function normalizationChecks(asciiCopies: Int): List<Check> {
  let ascii = repeatText(of: "plain ASCII ", count: asciiCopies)
  return [
    Check(name: "nfc combining acute", actual: norm.nfc(of: "e\u{301}"), expected: "\u{e9}"),
    Check(name: "nfd precomposed", actual: norm.nfd(of: "\u{e9}"), expected: "e\u{301}"),
    Check(name: "nfc angstrom singleton", actual: norm.nfc(of: "\u{212b}"), expected: "\u{c5}"),
    Check(name: "nfd angstrom singleton", actual: norm.nfd(of: "\u{212b}"), expected: "A\u{30a}"),
    Check(name: "nfc non-starter decomposition", actual: norm.nfc(of: "\u{344}"), expected: "\u{308}\u{301}"),
    Check(name: "nfc CJK compatibility", actual: norm.nfc(of: "\u{f900}"), expected: "\u{8c48}"),
    Check(name: "nfc astral CJK compatibility", actual: norm.nfc(of: "\u{2f800}"), expected: "\u{4e3d}"),
    Check(name: "nfc script exclusion", actual: norm.nfc(of: "\u{958}"), expected: "\u{915}\u{93c}"),
    Check(name: "nfd hangul", actual: norm.nfd(of: "\u{ac01}"), expected: "\u{1100}\u{1161}\u{11a8}"),
    Check(name: "nfc hangul jamo", actual: norm.nfc(of: "\u{1100}\u{1161}\u{11a8}"), expected: "\u{ac01}"),
    Check(name: "nfc hangul LV + T", actual: norm.nfc(of: "\u{ac00}\u{11a8}"), expected: "\u{ac01}"),
    Check(name: "nfc hangul L L V", actual: norm.nfc(of: "\u{1100}\u{1100}\u{1161}"), expected: "\u{1100}\u{ac00}"),
    Check(name: "nfd reorders marks", actual: norm.nfd(of: "a\u{301}\u{316}"), expected: "a\u{316}\u{301}"),
    Check(name: "nfc after reorder", actual: norm.nfc(of: "a\u{301}\u{316}"), expected: "\u{e1}\u{316}"),
    Check(name: "nfc blocked by lower class", actual: norm.nfc(of: "\u{1e0b}\u{323}"), expected: "\u{1e0d}\u{307}"),
    Check(name: "nfc no composite", actual: norm.nfc(of: "q\u{307}\u{323}"), expected: "q\u{323}\u{307}"),
    Check(name: "nfc starter pair", actual: norm.nfc(of: "\u{b47}\u{b3e}"), expected: "\u{b4b}"),
    Check(name: "nfd greek", actual: norm.nfd(of: "\u{1f04}"), expected: "\u{3b1}\u{313}\u{301}"),
    Check(name: "nfc greek", actual: norm.nfc(of: "\u{3b1}\u{313}\u{301}"), expected: "\u{1f04}"),
    Check(name: "nfc ascii fast path", actual: norm.nfc(of: ascii), expected: ascii),
    Check(name: "nfd ascii fast path", actual: norm.nfd(of: "plain"), expected: "plain"),
    Check(name: "isNfc composed", actual: normalForm(of: norm.isNfc(of: "\u{e9}")), expected: "Normalized"),
    Check(name: "isNfc decomposed", actual: normalForm(of: norm.isNfc(of: "e\u{301}")), expected: "NotNormalized"),
    Check(name: "isNfd decomposed", actual: normalForm(of: norm.isNfd(of: "e\u{301}")), expected: "Normalized"),
    Check(name: "isNfd composed", actual: normalForm(of: norm.isNfd(of: "\u{e9}")), expected: "NotNormalized"),
  ]
}

test "string text utilities" {
  return requireAll(checks: stringChecks(emoji: emojiText))
}

test "glob matching and rejection" {
  return requireAll(checks: globChecks(unused: 0))
}

test "regex matching, rejection and linear time" {
  return requireAll(checks: regexChecks(unused: 0))
}

test "unicode normalization" {
  return requireAll(checks: normalizationChecks(asciiCopies: 100))
}

type Failure = Failure(message: String)

/// The first check whose result differs from what it expects.
function requireAll(checks: List<Check>): Result<void, Failure> {
  return match checks {
    [] => Ok(void),
    [check, ...rest] => check.actual == check.expected
      ? requireAll(checks: rest)
      : Err(Failure(message: check.name + ": " + check.actual + " (expected " + check.expected + ")")),
  }
}

function globMatch(pattern: String, text: String): String {
  return match glob.compile(pattern: pattern) {
    Err(error) => "Err(" + error.message + ")",
    Ok(compiled) => match glob.matches(pattern: compiled, text: text) {
      Matched => "Matched",
      NotMatched => "NotMatched",
    },
  }
}

function globPath(pattern: String, path: String): String {
  return match glob.compile(pattern: pattern) {
    Err(error) => "Err(" + error.message + ")",
    Ok(compiled) => match glob.matchesPath(pattern: compiled, path: path) {
      Matched => "Matched",
      NotMatched => "NotMatched",
    },
  }
}

function globError(pattern: String): String {
  return match glob.compile(pattern: pattern) {
    Err(error) => error.message,
    Ok(_) => "compiled",
  }
}

/// A pattern that does not compile shows up as the check's actual value.
function withRegex(pattern: String, use: (compiled: Regex) => String): String {
  return match regex.compile(pattern: pattern) {
    Ok(compiled) => use(compiled: compiled),
    Err(error) => "Err(" + error.message + ")",
  }
}

function regexError(pattern: String): String {
  return match regex.compile(pattern: pattern) {
    Err(error) => error.message,
    Ok(_) => "compiled",
  }
}

function find(pattern: String, text: String): String {
  return withRegex(pattern: pattern, use: (compiled: Regex) => match regex.find(regex: compiled, text: text) {
    None => "None",
    Some(found) => showMatch(of: found),
  })
}

function findAll(pattern: String, text: String): String {
  return withRegex(pattern: pattern, use: (compiled: Regex) => "[" + string.join(
    items: list.map(over: regex.findAll(regex: compiled, text: text), transform: (found) => showMatch(of: found)),
    separator: ", ",
  ) + "]")
}

function isMatch(pattern: String, text: String): String {
  return withRegex(pattern: pattern, use: (compiled: Regex) => match regex.isMatch(regex: compiled, text: text) {
    Found => "Found",
    NotFound => "NotFound",
  })
}

function replace(pattern: String, text: String, with: String): String {
  return withRegex(pattern: pattern, use: (compiled: Regex) => regex.replace(regex: compiled, text: text, with: with))
}

function replaceAll(pattern: String, text: String, with: String): String {
  return withRegex(pattern: pattern, use: (compiled: Regex) => regex.replaceAll(regex: compiled, text: text, with: with))
}

function split(pattern: String, text: String): String {
  return withRegex(pattern: pattern, use: (compiled: Regex) => strings(of: regex.split(regex: compiled, text: text)))
}

function showMatch(of: Match): String {
  return int.toString(of: of.start) + ".." + int.toString(of: of.end) + " " + quote(of: of.text) + " ["
    + string.join(items: list.map(over: of.groups, transform: (group) => optionText(of: group)), separator: ", ") + "]"
}

function quote(of: String): String {
  let escaped = of
    |> string.replaceAll(target: "\\", with: "\\\\")
    |> string.replaceAll(target: "\"", with: "\\\"")
    |> string.replaceAll(target: "\n", with: "\\n")
    |> string.replaceAll(target: "\u{d}", with: "\\r")
    |> string.replaceAll(target: "\t", with: "\\t")
  return "\"" + escaped + "\""
}

function strings(of: List<String>): String {
  return "[" + string.join(items: list.map(over: of, transform: (item) => quote(of: item)), separator: ", ") + "]"
}

function ints(of: List<Int>): String {
  return "[" + string.join(items: list.map(over: of, transform: (item) => int.toString(of: item)), separator: ", ") + "]"
}

function optionText(of: Option<String>): String {
  return match of {
    Some(value) => "Some(" + quote(of: value) + ")",
    None => "None",
  }
}

function optionInt(of: Option<Int>): String {
  return match of {
    Some(value) => "Some(" + int.toString(of: value) + ")",
    None => "None",
  }
}

function repeated(of: Result<String, StringError>): String {
  return match of {
    Ok(value) => "Ok(" + quote(of: value) + ")",
    Err(NegativeCount) => "Err(NegativeCount)",
    Err(ResultTooLong) => "Err(ResultTooLong)",
  }
}

function emptiness(of: Emptiness): String {
  return match of {
    Empty => "Empty",
    NonEmpty => "NonEmpty",
  }
}

function blankness(of: Blankness): String {
  return match of {
    Blank => "Blank",
    NotBlank => "NotBlank",
  }
}

function affix(of: AffixMatch): String {
  return match of {
    AffixPresent => "AffixPresent",
    AffixAbsent => "AffixAbsent",
  }
}

function normalForm(of: NormalForm): String {
  return match of {
    Normalized => "Normalized",
    NotNormalized => "NotNormalized",
  }
}

function repeatText(of: String, count: Int): String {
  return match string.repeat(of: of, count: count) {
    Ok(value) => value,
    Err(_) => "",
  }
}

function elapsedSince(started: Int): Int {
  return match date.nowMs(unused: 0) - started {
    Ok(value) => value,
    Err(_) => 0,
  }
}

// Generous enough to absorb JIT warm-up on the web target; exponential
// backtracking on these inputs would take far longer.
function withinBudget(elapsed: Int): String {
  return if (elapsed < 500) { produce "yes" } else { produce "no (" + int.toString(of: elapsed) + " ms)" }
}

// "[" + `count` single-code-point ranges with gaps between them + "]".
function separatedClass(count: Int): String {
  return match string.fromCodePoints(of: evenCodes(remaining: count, code: 256, reversed: [])) {
    Ok(text) => "[" + text + "]",
    Err(_) => "",
  }
}

function evenCodes(remaining: Int, code: Int, reversed: List<Int>): List<Int> {
  if (remaining == 0) {
    return list.reverse(of: reversed)
  }
  return evenCodes(
    remaining: match remaining - 1 { Ok(value) => value, Err(_) => remaining },
    code: match code + 2 { Ok(value) => value, Err(_) => code },
    reversed: list.prepend(item: code, onto: reversed),
  )
}

function increment(of: Int): Int {
  return match of + 1 {
    Ok(value) => value,
    Err(_) => of,
  }
}

function length(of: List<Check>): Int {
  return match list.length(of: of) {
    Ok(value) => value,
    Err(_) => 0,
  }
}
