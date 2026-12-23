// uno:int — protocol methods for Int + mixed fixed-width (R-OP-OVERLOAD).
// Operators desugar here; shims use runtime checked numerics.

import "uno:u8"
import "uno:u16"
import "uno:u32"
import "uno:i32"
import { type Bytes } from "uno:bytes"
import "uno:bytes" as bytes
import "uno:internal/fixed_int_kernel" as fixed

/// Failure of `int.fromString` (non-integer text or out of safe range).
export type ParseError = | InvalidInt

extern "rt:compiler/int" {
  function add as rawAdd(left: Int, right: Int): Result<Int, ArithError>
  function sub as rawSub(left: Int, right: Int): Result<Int, ArithError>
  function mul as rawMul(left: Int, right: Int): Result<Int, ArithError>
  function div as rawDiv(left: Int, right: Int): Result<Int, ArithError>
  function rem as rawRem(left: Int, right: Int): Result<Int, ArithError>
  function neg as rawNeg(of: Int): Result<Int, ArithError>
  function eq as rawEq(left: Int, right: Int): Bool
  function lt as rawLt(left: Int, right: Int): Bool
  function le as rawLe(left: Int, right: Int): Bool
  function gt as rawGt(left: Int, right: Int): Bool
  function ge as rawGe(left: Int, right: Int): Bool
  function mixAdd as rawMixAdd(left: Int, right: Int): Result<Int, ArithError>
  function mixSub as rawMixSub(left: Int, right: Int): Result<Int, ArithError>
  function mixMul as rawMixMul(left: Int, right: Int): Result<Int, ArithError>
  function mixDiv as rawMixDiv(left: Int, right: Int): Result<Int, ArithError>
  function mixRem as rawMixRem(left: Int, right: Int): Result<Int, ArithError>
  function mixEq as rawMixEq(left: Int, right: Int): Bool
  function mixLt as rawMixLt(left: Int, right: Int): Bool
  function mixLe as rawMixLe(left: Int, right: Int): Bool
  function mixGt as rawMixGt(left: Int, right: Int): Bool
  function mixGe as rawMixGe(left: Int, right: Int): Bool
  function toFloat as rawToFloat(of: Int): Float
}

function rawToString(of: Int): String {
  return fixed.decimalString(of: of)
}

function rawFromString(of: String): Result<Int, ParseError> {
  let encoded = bytes.fromUtf8(of: of)
  let length = bytes.length(of: encoded)
  if (length == 0) {
    return Err(InvalidInt)
  }
  let first = byteAt(encoded: encoded, at: 0)
  let negative = first == 45
  let start = if (negative) { produce 1 } else { produce 0 }
  if (start == length) {
    return Err(InvalidInt)
  }
  return match parseNegativeDecimal(
    encoded: encoded,
    at: start,
    end: length,
    value: 0,
  ) {
    Err(_) => Err(InvalidInt),
    Ok(value) => if (negative) {
      produce Ok(value)
    } else {
      produce match 0 - value {
        Ok(positive) => Ok(positive),
        Err(_) => Err(InvalidInt),
      }
    },
  }
}

// Web builds keep the host's optimized decimal conversion. POSIX executes the
// checked Uno implementation, including the minimum Int without overflow.
extern "./int_shim.mjs" for web implements {
  toString as rawToString
  fromString as rawFromString
}

export function add(left: Int, right: Int): Result<Int, ArithError> {
  return rawAdd(left, right)
}

export function sub(left: Int, right: Int): Result<Int, ArithError> {
  return rawSub(left, right)
}

export function mul(left: Int, right: Int): Result<Int, ArithError> {
  return rawMul(left, right)
}

export function div(left: Int, right: Int): Result<Int, ArithError> {
  return rawDiv(left, right)
}

export function rem(left: Int, right: Int): Result<Int, ArithError> {
  return rawRem(left, right)
}

export function neg(of: Int): Result<Int, ArithError> {
  return rawNeg(of)
}

export function eq(left: Int, right: Int): Bool {
  return rawEq(left, right)
}

export function lt(left: Int, right: Int): Bool {
  return rawLt(left, right)
}

export function le(left: Int, right: Int): Bool {
  return rawLe(left, right)
}

export function gt(left: Int, right: Int): Bool {
  return rawGt(left, right)
}

export function ge(left: Int, right: Int): Bool {
  return rawGe(left, right)
}

export function add(left: U8, right: Int): Result<Int, ArithError> {
  return rawMixAdd(left: u8.toInt(of: left), right)
}

export function add(left: Int, right: U8): Result<Int, ArithError> {
  return rawMixAdd(left, right: u8.toInt(of: right))
}

export function sub(left: U8, right: Int): Result<Int, ArithError> {
  return rawMixSub(left: u8.toInt(of: left), right)
}

export function sub(left: Int, right: U8): Result<Int, ArithError> {
  return rawMixSub(left, right: u8.toInt(of: right))
}

export function mul(left: U8, right: Int): Result<Int, ArithError> {
  return rawMixMul(left: u8.toInt(of: left), right)
}

export function mul(left: Int, right: U8): Result<Int, ArithError> {
  return rawMixMul(left, right: u8.toInt(of: right))
}

export function div(left: U8, right: Int): Result<Int, ArithError> {
  return rawMixDiv(left: u8.toInt(of: left), right)
}

export function div(left: Int, right: U8): Result<Int, ArithError> {
  return rawMixDiv(left, right: u8.toInt(of: right))
}

export function rem(left: U8, right: Int): Result<Int, ArithError> {
  return rawMixRem(left: u8.toInt(of: left), right)
}

export function rem(left: Int, right: U8): Result<Int, ArithError> {
  return rawMixRem(left, right: u8.toInt(of: right))
}

export function eq(left: U8, right: Int): Bool {
  return rawMixEq(left: u8.toInt(of: left), right)
}

export function eq(left: Int, right: U8): Bool {
  return rawMixEq(left, right: u8.toInt(of: right))
}

export function lt(left: U8, right: Int): Bool {
  return rawMixLt(left: u8.toInt(of: left), right)
}

export function lt(left: Int, right: U8): Bool {
  return rawMixLt(left, right: u8.toInt(of: right))
}

export function le(left: U8, right: Int): Bool {
  return rawMixLe(left: u8.toInt(of: left), right)
}

export function le(left: Int, right: U8): Bool {
  return rawMixLe(left, right: u8.toInt(of: right))
}

export function gt(left: U8, right: Int): Bool {
  return rawMixGt(left: u8.toInt(of: left), right)
}

export function gt(left: Int, right: U8): Bool {
  return rawMixGt(left, right: u8.toInt(of: right))
}

export function ge(left: U8, right: Int): Bool {
  return rawMixGe(left: u8.toInt(of: left), right)
}

export function ge(left: Int, right: U8): Bool {
  return rawMixGe(left, right: u8.toInt(of: right))
}

export function add(left: U16, right: Int): Result<Int, ArithError> {
  return rawMixAdd(left: u16.toInt(of: left), right)
}

export function add(left: Int, right: U16): Result<Int, ArithError> {
  return rawMixAdd(left, right: u16.toInt(of: right))
}

export function sub(left: U16, right: Int): Result<Int, ArithError> {
  return rawMixSub(left: u16.toInt(of: left), right)
}

export function sub(left: Int, right: U16): Result<Int, ArithError> {
  return rawMixSub(left, right: u16.toInt(of: right))
}

export function mul(left: U16, right: Int): Result<Int, ArithError> {
  return rawMixMul(left: u16.toInt(of: left), right)
}

export function mul(left: Int, right: U16): Result<Int, ArithError> {
  return rawMixMul(left, right: u16.toInt(of: right))
}

export function div(left: U16, right: Int): Result<Int, ArithError> {
  return rawMixDiv(left: u16.toInt(of: left), right)
}

export function div(left: Int, right: U16): Result<Int, ArithError> {
  return rawMixDiv(left, right: u16.toInt(of: right))
}

export function rem(left: U16, right: Int): Result<Int, ArithError> {
  return rawMixRem(left: u16.toInt(of: left), right)
}

export function rem(left: Int, right: U16): Result<Int, ArithError> {
  return rawMixRem(left, right: u16.toInt(of: right))
}

export function eq(left: U16, right: Int): Bool {
  return rawMixEq(left: u16.toInt(of: left), right)
}

export function eq(left: Int, right: U16): Bool {
  return rawMixEq(left, right: u16.toInt(of: right))
}

export function lt(left: U16, right: Int): Bool {
  return rawMixLt(left: u16.toInt(of: left), right)
}

export function lt(left: Int, right: U16): Bool {
  return rawMixLt(left, right: u16.toInt(of: right))
}

export function le(left: U16, right: Int): Bool {
  return rawMixLe(left: u16.toInt(of: left), right)
}

export function le(left: Int, right: U16): Bool {
  return rawMixLe(left, right: u16.toInt(of: right))
}

export function gt(left: U16, right: Int): Bool {
  return rawMixGt(left: u16.toInt(of: left), right)
}

export function gt(left: Int, right: U16): Bool {
  return rawMixGt(left, right: u16.toInt(of: right))
}

export function ge(left: U16, right: Int): Bool {
  return rawMixGe(left: u16.toInt(of: left), right)
}

export function ge(left: Int, right: U16): Bool {
  return rawMixGe(left, right: u16.toInt(of: right))
}

export function add(left: U32, right: Int): Result<Int, ArithError> {
  return rawMixAdd(left: u32.toInt(of: left), right)
}

export function add(left: Int, right: U32): Result<Int, ArithError> {
  return rawMixAdd(left, right: u32.toInt(of: right))
}

export function sub(left: U32, right: Int): Result<Int, ArithError> {
  return rawMixSub(left: u32.toInt(of: left), right)
}

export function sub(left: Int, right: U32): Result<Int, ArithError> {
  return rawMixSub(left, right: u32.toInt(of: right))
}

export function mul(left: U32, right: Int): Result<Int, ArithError> {
  return rawMixMul(left: u32.toInt(of: left), right)
}

export function mul(left: Int, right: U32): Result<Int, ArithError> {
  return rawMixMul(left, right: u32.toInt(of: right))
}

export function div(left: U32, right: Int): Result<Int, ArithError> {
  return rawMixDiv(left: u32.toInt(of: left), right)
}

export function div(left: Int, right: U32): Result<Int, ArithError> {
  return rawMixDiv(left, right: u32.toInt(of: right))
}

export function rem(left: U32, right: Int): Result<Int, ArithError> {
  return rawMixRem(left: u32.toInt(of: left), right)
}

export function rem(left: Int, right: U32): Result<Int, ArithError> {
  return rawMixRem(left, right: u32.toInt(of: right))
}

export function eq(left: U32, right: Int): Bool {
  return rawMixEq(left: u32.toInt(of: left), right)
}

export function eq(left: Int, right: U32): Bool {
  return rawMixEq(left, right: u32.toInt(of: right))
}

export function lt(left: U32, right: Int): Bool {
  return rawMixLt(left: u32.toInt(of: left), right)
}

export function lt(left: Int, right: U32): Bool {
  return rawMixLt(left, right: u32.toInt(of: right))
}

export function le(left: U32, right: Int): Bool {
  return rawMixLe(left: u32.toInt(of: left), right)
}

export function le(left: Int, right: U32): Bool {
  return rawMixLe(left, right: u32.toInt(of: right))
}

export function gt(left: U32, right: Int): Bool {
  return rawMixGt(left: u32.toInt(of: left), right)
}

export function gt(left: Int, right: U32): Bool {
  return rawMixGt(left, right: u32.toInt(of: right))
}

export function ge(left: U32, right: Int): Bool {
  return rawMixGe(left: u32.toInt(of: left), right)
}

export function ge(left: Int, right: U32): Bool {
  return rawMixGe(left, right: u32.toInt(of: right))
}

export function add(left: I32, right: Int): Result<Int, ArithError> {
  return rawMixAdd(left: i32.toInt(of: left), right)
}

export function add(left: Int, right: I32): Result<Int, ArithError> {
  return rawMixAdd(left, right: i32.toInt(of: right))
}

export function sub(left: I32, right: Int): Result<Int, ArithError> {
  return rawMixSub(left: i32.toInt(of: left), right)
}

export function sub(left: Int, right: I32): Result<Int, ArithError> {
  return rawMixSub(left, right: i32.toInt(of: right))
}

export function mul(left: I32, right: Int): Result<Int, ArithError> {
  return rawMixMul(left: i32.toInt(of: left), right)
}

export function mul(left: Int, right: I32): Result<Int, ArithError> {
  return rawMixMul(left, right: i32.toInt(of: right))
}

export function div(left: I32, right: Int): Result<Int, ArithError> {
  return rawMixDiv(left: i32.toInt(of: left), right)
}

export function div(left: Int, right: I32): Result<Int, ArithError> {
  return rawMixDiv(left, right: i32.toInt(of: right))
}

export function rem(left: I32, right: Int): Result<Int, ArithError> {
  return rawMixRem(left: i32.toInt(of: left), right)
}

export function rem(left: Int, right: I32): Result<Int, ArithError> {
  return rawMixRem(left, right: i32.toInt(of: right))
}

export function eq(left: I32, right: Int): Bool {
  return rawMixEq(left: i32.toInt(of: left), right)
}

export function eq(left: Int, right: I32): Bool {
  return rawMixEq(left, right: i32.toInt(of: right))
}

export function lt(left: I32, right: Int): Bool {
  return rawMixLt(left: i32.toInt(of: left), right)
}

export function lt(left: Int, right: I32): Bool {
  return rawMixLt(left, right: i32.toInt(of: right))
}

export function le(left: I32, right: Int): Bool {
  return rawMixLe(left: i32.toInt(of: left), right)
}

export function le(left: Int, right: I32): Bool {
  return rawMixLe(left, right: i32.toInt(of: right))
}

export function gt(left: I32, right: Int): Bool {
  return rawMixGt(left: i32.toInt(of: left), right)
}

export function gt(left: Int, right: I32): Bool {
  return rawMixGt(left, right: i32.toInt(of: right))
}

export function ge(left: I32, right: Int): Bool {
  return rawMixGe(left: i32.toInt(of: left), right)
}

export function ge(left: Int, right: I32): Bool {
  return rawMixGe(left, right: i32.toInt(of: right))
}

export function add(left: U8, right: U16): Result<Int, ArithError> {
  return rawMixAdd(left: u8.toInt(of: left), right: u16.toInt(of: right))
}

export function sub(left: U8, right: U16): Result<Int, ArithError> {
  return rawMixSub(left: u8.toInt(of: left), right: u16.toInt(of: right))
}

export function mul(left: U8, right: U16): Result<Int, ArithError> {
  return rawMixMul(left: u8.toInt(of: left), right: u16.toInt(of: right))
}

export function div(left: U8, right: U16): Result<Int, ArithError> {
  return rawMixDiv(left: u8.toInt(of: left), right: u16.toInt(of: right))
}

export function rem(left: U8, right: U16): Result<Int, ArithError> {
  return rawMixRem(left: u8.toInt(of: left), right: u16.toInt(of: right))
}

export function eq(left: U8, right: U16): Bool {
  return rawMixEq(left: u8.toInt(of: left), right: u16.toInt(of: right))
}

export function lt(left: U8, right: U16): Bool {
  return rawMixLt(left: u8.toInt(of: left), right: u16.toInt(of: right))
}

export function le(left: U8, right: U16): Bool {
  return rawMixLe(left: u8.toInt(of: left), right: u16.toInt(of: right))
}

export function gt(left: U8, right: U16): Bool {
  return rawMixGt(left: u8.toInt(of: left), right: u16.toInt(of: right))
}

export function ge(left: U8, right: U16): Bool {
  return rawMixGe(left: u8.toInt(of: left), right: u16.toInt(of: right))
}

export function add(left: U8, right: U32): Result<Int, ArithError> {
  return rawMixAdd(left: u8.toInt(of: left), right: u32.toInt(of: right))
}

export function sub(left: U8, right: U32): Result<Int, ArithError> {
  return rawMixSub(left: u8.toInt(of: left), right: u32.toInt(of: right))
}

export function mul(left: U8, right: U32): Result<Int, ArithError> {
  return rawMixMul(left: u8.toInt(of: left), right: u32.toInt(of: right))
}

export function div(left: U8, right: U32): Result<Int, ArithError> {
  return rawMixDiv(left: u8.toInt(of: left), right: u32.toInt(of: right))
}

export function rem(left: U8, right: U32): Result<Int, ArithError> {
  return rawMixRem(left: u8.toInt(of: left), right: u32.toInt(of: right))
}

export function eq(left: U8, right: U32): Bool {
  return rawMixEq(left: u8.toInt(of: left), right: u32.toInt(of: right))
}

export function lt(left: U8, right: U32): Bool {
  return rawMixLt(left: u8.toInt(of: left), right: u32.toInt(of: right))
}

export function le(left: U8, right: U32): Bool {
  return rawMixLe(left: u8.toInt(of: left), right: u32.toInt(of: right))
}

export function gt(left: U8, right: U32): Bool {
  return rawMixGt(left: u8.toInt(of: left), right: u32.toInt(of: right))
}

export function ge(left: U8, right: U32): Bool {
  return rawMixGe(left: u8.toInt(of: left), right: u32.toInt(of: right))
}

export function add(left: U8, right: I32): Result<Int, ArithError> {
  return rawMixAdd(left: u8.toInt(of: left), right: i32.toInt(of: right))
}

export function sub(left: U8, right: I32): Result<Int, ArithError> {
  return rawMixSub(left: u8.toInt(of: left), right: i32.toInt(of: right))
}

export function mul(left: U8, right: I32): Result<Int, ArithError> {
  return rawMixMul(left: u8.toInt(of: left), right: i32.toInt(of: right))
}

export function div(left: U8, right: I32): Result<Int, ArithError> {
  return rawMixDiv(left: u8.toInt(of: left), right: i32.toInt(of: right))
}

export function rem(left: U8, right: I32): Result<Int, ArithError> {
  return rawMixRem(left: u8.toInt(of: left), right: i32.toInt(of: right))
}

export function eq(left: U8, right: I32): Bool {
  return rawMixEq(left: u8.toInt(of: left), right: i32.toInt(of: right))
}

export function lt(left: U8, right: I32): Bool {
  return rawMixLt(left: u8.toInt(of: left), right: i32.toInt(of: right))
}

export function le(left: U8, right: I32): Bool {
  return rawMixLe(left: u8.toInt(of: left), right: i32.toInt(of: right))
}

export function gt(left: U8, right: I32): Bool {
  return rawMixGt(left: u8.toInt(of: left), right: i32.toInt(of: right))
}

export function ge(left: U8, right: I32): Bool {
  return rawMixGe(left: u8.toInt(of: left), right: i32.toInt(of: right))
}

export function add(left: U16, right: U8): Result<Int, ArithError> {
  return rawMixAdd(left: u16.toInt(of: left), right: u8.toInt(of: right))
}

export function sub(left: U16, right: U8): Result<Int, ArithError> {
  return rawMixSub(left: u16.toInt(of: left), right: u8.toInt(of: right))
}

export function mul(left: U16, right: U8): Result<Int, ArithError> {
  return rawMixMul(left: u16.toInt(of: left), right: u8.toInt(of: right))
}

export function div(left: U16, right: U8): Result<Int, ArithError> {
  return rawMixDiv(left: u16.toInt(of: left), right: u8.toInt(of: right))
}

export function rem(left: U16, right: U8): Result<Int, ArithError> {
  return rawMixRem(left: u16.toInt(of: left), right: u8.toInt(of: right))
}

export function eq(left: U16, right: U8): Bool {
  return rawMixEq(left: u16.toInt(of: left), right: u8.toInt(of: right))
}

export function lt(left: U16, right: U8): Bool {
  return rawMixLt(left: u16.toInt(of: left), right: u8.toInt(of: right))
}

export function le(left: U16, right: U8): Bool {
  return rawMixLe(left: u16.toInt(of: left), right: u8.toInt(of: right))
}

export function gt(left: U16, right: U8): Bool {
  return rawMixGt(left: u16.toInt(of: left), right: u8.toInt(of: right))
}

export function ge(left: U16, right: U8): Bool {
  return rawMixGe(left: u16.toInt(of: left), right: u8.toInt(of: right))
}

export function add(left: U16, right: U32): Result<Int, ArithError> {
  return rawMixAdd(left: u16.toInt(of: left), right: u32.toInt(of: right))
}

export function sub(left: U16, right: U32): Result<Int, ArithError> {
  return rawMixSub(left: u16.toInt(of: left), right: u32.toInt(of: right))
}

export function mul(left: U16, right: U32): Result<Int, ArithError> {
  return rawMixMul(left: u16.toInt(of: left), right: u32.toInt(of: right))
}

export function div(left: U16, right: U32): Result<Int, ArithError> {
  return rawMixDiv(left: u16.toInt(of: left), right: u32.toInt(of: right))
}

export function rem(left: U16, right: U32): Result<Int, ArithError> {
  return rawMixRem(left: u16.toInt(of: left), right: u32.toInt(of: right))
}

export function eq(left: U16, right: U32): Bool {
  return rawMixEq(left: u16.toInt(of: left), right: u32.toInt(of: right))
}

export function lt(left: U16, right: U32): Bool {
  return rawMixLt(left: u16.toInt(of: left), right: u32.toInt(of: right))
}

export function le(left: U16, right: U32): Bool {
  return rawMixLe(left: u16.toInt(of: left), right: u32.toInt(of: right))
}

export function gt(left: U16, right: U32): Bool {
  return rawMixGt(left: u16.toInt(of: left), right: u32.toInt(of: right))
}

export function ge(left: U16, right: U32): Bool {
  return rawMixGe(left: u16.toInt(of: left), right: u32.toInt(of: right))
}

export function add(left: U16, right: I32): Result<Int, ArithError> {
  return rawMixAdd(left: u16.toInt(of: left), right: i32.toInt(of: right))
}

export function sub(left: U16, right: I32): Result<Int, ArithError> {
  return rawMixSub(left: u16.toInt(of: left), right: i32.toInt(of: right))
}

export function mul(left: U16, right: I32): Result<Int, ArithError> {
  return rawMixMul(left: u16.toInt(of: left), right: i32.toInt(of: right))
}

export function div(left: U16, right: I32): Result<Int, ArithError> {
  return rawMixDiv(left: u16.toInt(of: left), right: i32.toInt(of: right))
}

export function rem(left: U16, right: I32): Result<Int, ArithError> {
  return rawMixRem(left: u16.toInt(of: left), right: i32.toInt(of: right))
}

export function eq(left: U16, right: I32): Bool {
  return rawMixEq(left: u16.toInt(of: left), right: i32.toInt(of: right))
}

export function lt(left: U16, right: I32): Bool {
  return rawMixLt(left: u16.toInt(of: left), right: i32.toInt(of: right))
}

export function le(left: U16, right: I32): Bool {
  return rawMixLe(left: u16.toInt(of: left), right: i32.toInt(of: right))
}

export function gt(left: U16, right: I32): Bool {
  return rawMixGt(left: u16.toInt(of: left), right: i32.toInt(of: right))
}

export function ge(left: U16, right: I32): Bool {
  return rawMixGe(left: u16.toInt(of: left), right: i32.toInt(of: right))
}

export function add(left: U32, right: U8): Result<Int, ArithError> {
  return rawMixAdd(left: u32.toInt(of: left), right: u8.toInt(of: right))
}

export function sub(left: U32, right: U8): Result<Int, ArithError> {
  return rawMixSub(left: u32.toInt(of: left), right: u8.toInt(of: right))
}

export function mul(left: U32, right: U8): Result<Int, ArithError> {
  return rawMixMul(left: u32.toInt(of: left), right: u8.toInt(of: right))
}

export function div(left: U32, right: U8): Result<Int, ArithError> {
  return rawMixDiv(left: u32.toInt(of: left), right: u8.toInt(of: right))
}

export function rem(left: U32, right: U8): Result<Int, ArithError> {
  return rawMixRem(left: u32.toInt(of: left), right: u8.toInt(of: right))
}

export function eq(left: U32, right: U8): Bool {
  return rawMixEq(left: u32.toInt(of: left), right: u8.toInt(of: right))
}

export function lt(left: U32, right: U8): Bool {
  return rawMixLt(left: u32.toInt(of: left), right: u8.toInt(of: right))
}

export function le(left: U32, right: U8): Bool {
  return rawMixLe(left: u32.toInt(of: left), right: u8.toInt(of: right))
}

export function gt(left: U32, right: U8): Bool {
  return rawMixGt(left: u32.toInt(of: left), right: u8.toInt(of: right))
}

export function ge(left: U32, right: U8): Bool {
  return rawMixGe(left: u32.toInt(of: left), right: u8.toInt(of: right))
}

export function add(left: U32, right: U16): Result<Int, ArithError> {
  return rawMixAdd(left: u32.toInt(of: left), right: u16.toInt(of: right))
}

export function sub(left: U32, right: U16): Result<Int, ArithError> {
  return rawMixSub(left: u32.toInt(of: left), right: u16.toInt(of: right))
}

export function mul(left: U32, right: U16): Result<Int, ArithError> {
  return rawMixMul(left: u32.toInt(of: left), right: u16.toInt(of: right))
}

export function div(left: U32, right: U16): Result<Int, ArithError> {
  return rawMixDiv(left: u32.toInt(of: left), right: u16.toInt(of: right))
}

export function rem(left: U32, right: U16): Result<Int, ArithError> {
  return rawMixRem(left: u32.toInt(of: left), right: u16.toInt(of: right))
}

export function eq(left: U32, right: U16): Bool {
  return rawMixEq(left: u32.toInt(of: left), right: u16.toInt(of: right))
}

export function lt(left: U32, right: U16): Bool {
  return rawMixLt(left: u32.toInt(of: left), right: u16.toInt(of: right))
}

export function le(left: U32, right: U16): Bool {
  return rawMixLe(left: u32.toInt(of: left), right: u16.toInt(of: right))
}

export function gt(left: U32, right: U16): Bool {
  return rawMixGt(left: u32.toInt(of: left), right: u16.toInt(of: right))
}

export function ge(left: U32, right: U16): Bool {
  return rawMixGe(left: u32.toInt(of: left), right: u16.toInt(of: right))
}

export function add(left: U32, right: I32): Result<Int, ArithError> {
  return rawMixAdd(left: u32.toInt(of: left), right: i32.toInt(of: right))
}

export function sub(left: U32, right: I32): Result<Int, ArithError> {
  return rawMixSub(left: u32.toInt(of: left), right: i32.toInt(of: right))
}

export function mul(left: U32, right: I32): Result<Int, ArithError> {
  return rawMixMul(left: u32.toInt(of: left), right: i32.toInt(of: right))
}

export function div(left: U32, right: I32): Result<Int, ArithError> {
  return rawMixDiv(left: u32.toInt(of: left), right: i32.toInt(of: right))
}

export function rem(left: U32, right: I32): Result<Int, ArithError> {
  return rawMixRem(left: u32.toInt(of: left), right: i32.toInt(of: right))
}

export function eq(left: U32, right: I32): Bool {
  return rawMixEq(left: u32.toInt(of: left), right: i32.toInt(of: right))
}

export function lt(left: U32, right: I32): Bool {
  return rawMixLt(left: u32.toInt(of: left), right: i32.toInt(of: right))
}

export function le(left: U32, right: I32): Bool {
  return rawMixLe(left: u32.toInt(of: left), right: i32.toInt(of: right))
}

export function gt(left: U32, right: I32): Bool {
  return rawMixGt(left: u32.toInt(of: left), right: i32.toInt(of: right))
}

export function ge(left: U32, right: I32): Bool {
  return rawMixGe(left: u32.toInt(of: left), right: i32.toInt(of: right))
}

export function add(left: I32, right: U8): Result<Int, ArithError> {
  return rawMixAdd(left: i32.toInt(of: left), right: u8.toInt(of: right))
}

export function sub(left: I32, right: U8): Result<Int, ArithError> {
  return rawMixSub(left: i32.toInt(of: left), right: u8.toInt(of: right))
}

export function mul(left: I32, right: U8): Result<Int, ArithError> {
  return rawMixMul(left: i32.toInt(of: left), right: u8.toInt(of: right))
}

export function div(left: I32, right: U8): Result<Int, ArithError> {
  return rawMixDiv(left: i32.toInt(of: left), right: u8.toInt(of: right))
}

export function rem(left: I32, right: U8): Result<Int, ArithError> {
  return rawMixRem(left: i32.toInt(of: left), right: u8.toInt(of: right))
}

export function eq(left: I32, right: U8): Bool {
  return rawMixEq(left: i32.toInt(of: left), right: u8.toInt(of: right))
}

export function lt(left: I32, right: U8): Bool {
  return rawMixLt(left: i32.toInt(of: left), right: u8.toInt(of: right))
}

export function le(left: I32, right: U8): Bool {
  return rawMixLe(left: i32.toInt(of: left), right: u8.toInt(of: right))
}

export function gt(left: I32, right: U8): Bool {
  return rawMixGt(left: i32.toInt(of: left), right: u8.toInt(of: right))
}

export function ge(left: I32, right: U8): Bool {
  return rawMixGe(left: i32.toInt(of: left), right: u8.toInt(of: right))
}

export function add(left: I32, right: U16): Result<Int, ArithError> {
  return rawMixAdd(left: i32.toInt(of: left), right: u16.toInt(of: right))
}

export function sub(left: I32, right: U16): Result<Int, ArithError> {
  return rawMixSub(left: i32.toInt(of: left), right: u16.toInt(of: right))
}

export function mul(left: I32, right: U16): Result<Int, ArithError> {
  return rawMixMul(left: i32.toInt(of: left), right: u16.toInt(of: right))
}

export function div(left: I32, right: U16): Result<Int, ArithError> {
  return rawMixDiv(left: i32.toInt(of: left), right: u16.toInt(of: right))
}

export function rem(left: I32, right: U16): Result<Int, ArithError> {
  return rawMixRem(left: i32.toInt(of: left), right: u16.toInt(of: right))
}

export function eq(left: I32, right: U16): Bool {
  return rawMixEq(left: i32.toInt(of: left), right: u16.toInt(of: right))
}

export function lt(left: I32, right: U16): Bool {
  return rawMixLt(left: i32.toInt(of: left), right: u16.toInt(of: right))
}

export function le(left: I32, right: U16): Bool {
  return rawMixLe(left: i32.toInt(of: left), right: u16.toInt(of: right))
}

export function gt(left: I32, right: U16): Bool {
  return rawMixGt(left: i32.toInt(of: left), right: u16.toInt(of: right))
}

export function ge(left: I32, right: U16): Bool {
  return rawMixGe(left: i32.toInt(of: left), right: u16.toInt(of: right))
}

export function add(left: I32, right: U32): Result<Int, ArithError> {
  return rawMixAdd(left: i32.toInt(of: left), right: u32.toInt(of: right))
}

export function sub(left: I32, right: U32): Result<Int, ArithError> {
  return rawMixSub(left: i32.toInt(of: left), right: u32.toInt(of: right))
}

export function mul(left: I32, right: U32): Result<Int, ArithError> {
  return rawMixMul(left: i32.toInt(of: left), right: u32.toInt(of: right))
}

export function div(left: I32, right: U32): Result<Int, ArithError> {
  return rawMixDiv(left: i32.toInt(of: left), right: u32.toInt(of: right))
}

export function rem(left: I32, right: U32): Result<Int, ArithError> {
  return rawMixRem(left: i32.toInt(of: left), right: u32.toInt(of: right))
}

export function eq(left: I32, right: U32): Bool {
  return rawMixEq(left: i32.toInt(of: left), right: u32.toInt(of: right))
}

export function lt(left: I32, right: U32): Bool {
  return rawMixLt(left: i32.toInt(of: left), right: u32.toInt(of: right))
}

export function le(left: I32, right: U32): Bool {
  return rawMixLe(left: i32.toInt(of: left), right: u32.toInt(of: right))
}

export function gt(left: I32, right: U32): Bool {
  return rawMixGt(left: i32.toInt(of: left), right: u32.toInt(of: right))
}

export function ge(left: I32, right: U32): Bool {
  return rawMixGe(left: i32.toInt(of: left), right: u32.toInt(of: right))
}

export function toString(of: Int): String {
  return rawToString(of)
}

export function toFloat(of: Int): Float {
  return rawToFloat(of)
}

/// Parse a base-10 integer string (`"-42"`, `"0"`). Rejects empty, floats, and junk.
export function fromString(of: String): Result<Int, ParseError> {
  return rawFromString(of)
}

function parseNegativeDecimal(
  encoded: Bytes,
  at: Int,
  end: Int,
  value: Int,
): Result<Int, ParseError> {
  if (at == end) {
    return Ok(value)
  }
  let raw = byteAt(encoded: encoded, at: at)
  if (raw < 48 || raw > 57) {
    return Err(InvalidInt)
  }
  let digit = try decimalSub(left: raw, right: 48)
  let shifted = try decimalMul(left: value, right: 10)
  let next = try decimalSub(left: shifted, right: digit)
  if (next < -9007199254740991) {
    return Err(InvalidInt)
  }
  let nextAt = try decimalAdd(left: at, right: 1)
  return parseNegativeDecimal(
    encoded: encoded,
    at: nextAt,
    end: end,
    value: next,
  )
}

function decimalAdd(left: Int, right: Int): Result<Int, ParseError> {
  return match left + right {
    Ok(value) => Ok(value),
    Err(_) => Err(InvalidInt),
  }
}

function decimalSub(left: Int, right: Int): Result<Int, ParseError> {
  return match left - right {
    Ok(value) => Ok(value),
    Err(_) => Err(InvalidInt),
  }
}

function decimalMul(left: Int, right: Int): Result<Int, ParseError> {
  return match left * right {
    Ok(value) => Ok(value),
    Err(_) => Err(InvalidInt),
  }
}

function byteAt(encoded: Bytes, at: Int): Int {
  return match bytes.readU8(of: encoded, at: at) {
    Ok(value) => value,
    Err(_) => panic("Int decimal byte index invariant"),
  }
}
