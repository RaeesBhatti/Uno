// Binary spelling and Pratt binding powers shared by parser and formatter.
import { type BinOp, OpAdd, OpSub, OpMul, OpDiv, OpRem, OpEq, OpNe,
  OpLt, OpLe, OpGt, OpGe, OpAnd, OpOr, OpCoalesce } from "file:./ast.uno"

type BinarySyntax = BinarySyntax(symbol: String, leftBinding: Int, rightBinding: Int)

export let pipeBinding: Int = 1
export let ternaryBinding: Int = 2
export let postfixBinding: Int = 21
export let prefixBinding: Int = match postfixBinding - 1 {
  Ok(value) => value,
  Err(_) => panic("prefix operator binding power underflow"),
}

export function tighterThan(binding: Int): Int {
  return match binding + 1 {
    Ok(value) => value,
    Err(_) => panic("operator binding power overflow"),
  }
}

export function binary(op: BinOp): BinarySyntax {
  return match op {
    OpOr => BinarySyntax(symbol: "||", leftBinding: 3, rightBinding: 4),
    OpAnd => BinarySyntax(symbol: "&&", leftBinding: 5, rightBinding: 6),
    OpCoalesce => BinarySyntax(symbol: "??", leftBinding: 7, rightBinding: 7),
    OpEq => BinarySyntax(symbol: "==", leftBinding: 9, rightBinding: 10),
    OpNe => BinarySyntax(symbol: "!=", leftBinding: 9, rightBinding: 10),
    OpLt => BinarySyntax(symbol: "<", leftBinding: 9, rightBinding: 10),
    OpLe => BinarySyntax(symbol: "<=", leftBinding: 9, rightBinding: 10),
    OpGt => BinarySyntax(symbol: ">", leftBinding: 9, rightBinding: 10),
    OpGe => BinarySyntax(symbol: ">=", leftBinding: 9, rightBinding: 10),
    OpAdd => BinarySyntax(symbol: "+", leftBinding: 11, rightBinding: 12),
    OpSub => BinarySyntax(symbol: "-", leftBinding: 11, rightBinding: 12),
    OpMul => BinarySyntax(symbol: "*", leftBinding: 13, rightBinding: 14),
    OpDiv => BinarySyntax(symbol: "/", leftBinding: 13, rightBinding: 14),
    OpRem => BinarySyntax(symbol: "%", leftBinding: 13, rightBinding: 14),
  }
}

// A right-associative operator must group an equally binding left operand.
export function leftOperandMin(op: BinOp): Int {
  let syntax = binary(op: op)
  return if (syntax.leftBinding == syntax.rightBinding) {
    produce tighterThan(binding: syntax.leftBinding)
  } else {
    produce syntax.leftBinding
  }
}
