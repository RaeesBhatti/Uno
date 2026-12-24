// `float.parseFiniteDecimal` accepts one decimal syntax on both targets, not what
// the C or JavaScript number reader of the target happens to accept.

import "uno:float" as float
import "uno:log"
import "uno:string" as string

type Case = Case(source: String, from: Int, to: Int, expected: Option<Float>)

function whole(source: String, expected: Option<Float>): Case {
  return Case(source: source, from: 0, to: string.utf8ByteLength(of: source), expected: expected)
}

let cases: List<Case> = [
  whole(source: "\u{feff}1", expected: None),
  Case(source: "é", from: 0, to: 1, expected: None),
  Case(source: "é1", from: 1, to: 3, expected: None),
  Case(source: "é1.5é", from: 2, to: 5, expected: Some(1.5)),
  whole(source: " 1", expected: None),
  whole(source: "1 ", expected: None),
  whole(source: "\n1", expected: None),
  whole(source: "\u{a0}1", expected: None),
  whole(source: "1\u{0}", expected: None),
  whole(source: "0x10", expected: None),
  whole(source: "0b1", expected: None),
  whole(source: "inf", expected: None),
  whole(source: "Infinity", expected: None),
  whole(source: "nan", expected: None),
  whole(source: "1_0", expected: None),
  whole(source: "1,5", expected: None),
  whole(source: ".", expected: None),
  whole(source: "-", expected: None),
  whole(source: "e5", expected: None),
  whole(source: "1e", expected: None),
  whole(source: "1e+", expected: None),
  whole(source: "1.5.2", expected: None),
  whole(source: "--1", expected: None),
  whole(source: "1e309", expected: None),
  whole(source: "1.", expected: Some(1.0)),
  whole(source: ".5", expected: Some(0.5)),
  whole(source: "+1", expected: Some(1.0)),
  whole(source: "007", expected: Some(7.0)),
  whole(source: "-1.25E+2", expected: Some(-125.0)),
  Case(source: "1", from: 0, to: 0, expected: None),
  Case(source: "1", from: -1, to: 1, expected: None),
  Case(source: "1", from: 0, to: 2, expected: None),
]

function failures(remaining: List<Case>): Int {
  return match remaining {
    [] => 0,
    [Case(source, from, to, expected), ...rest] => {
      let actual = float.parseFiniteDecimal(source: source, from: from, to: to)
      if (actual != expected) {
        log.error(message: "FAIL " + inspect(source) + ": " + inspect(actual))
      }
      let others = failures(remaining: rest)
      produce actual == expected ? others : 1
    },
  }
}

export function main(): Int {
  return failures(remaining: cases)
}
