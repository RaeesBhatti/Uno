import "uno:int" as int
import { InvalidInt } from "uno:int"
import "uno:u8" as u8
import "uno:u16" as u16
import "uno:u32" as u32
import "uno:i32" as i32
import "uno:uint" as uint
import { Overflow } from "uno:core"

function u8OrderCode(greater: U8, lesser: U8): Int {
  if (greater > lesser && lesser <= greater && greater != lesser && greater == greater) {
    return 0
  }

  return 1
}

function i32OrderCode(lesser: I32, greater: I32): Int {
  if (lesser < greater) { return 0 } else { return 1 }
}

export function main(): Int {
  let a8: U8 = 250
  let b8: U8 = 5
  let six8: U8 = 6
  let z8: U8 = 0
  let add8 = match a8 + b8 { Ok(value) => u8.toInt(of: value) == 255, Err(_) => false }
  let addOverflow8 = match a8 + six8 { Err(Overflow) => true, _ => false }
  let subOverflow8 = match b8 - a8 { Err(Overflow) => true, _ => false }
  let mul8 = match b8 * b8 { Ok(value) => u8.toInt(of: value) == 25, Err(_) => false }
  let div8 = match a8 / b8 { Ok(value) => u8.toInt(of: value) == 50, Err(_) => false }
  let rem8 = match a8 % b8 { Ok(value) => u8.toInt(of: value) == 0, Err(_) => false }
  let negZero8 = match -z8 { Ok(value) => u8.toInt(of: value) == 0, Err(_) => false }
  let negOverflow8 = match -b8 { Err(Overflow) => true, _ => false }
  if (!(add8)) { return 11 }
  if (!(addOverflow8)) { return 12 }
  if (!(subOverflow8)) { return 13 }
  if (!(mul8)) { return 14 }
  if (!(div8)) { return 15 }
  if (!(rem8)) { return 16 }
  if (!(negZero8)) { return 17 }
  if (!(negOverflow8)) { return 18 }
  if (u8OrderCode(greater: a8, lesser: b8) != 0) { return 19 }

  let a16: U16 = 65530
  let b16: U16 = 5
  let six16: U16 = 6
  let add16 = match a16 + b16 { Ok(value) => u16.toInt(of: value) == 65535, Err(_) => false }
  let overflow16 = match a16 + six16 { Err(Overflow) => true, _ => false }
  let mul16 = match b16 * b16 { Ok(value) => u16.toInt(of: value) == 25, Err(_) => false }
  if (!(add16) || !(overflow16) || !(mul16) || !(a16 > b16)) {
    return 2
  }

  let a32: U32 = 4294967290
  let b32: U32 = 5
  let six32: U32 = 6
  let add32 = match a32 + b32 { Ok(value) => u32.toInt(of: value) == 4294967295, Err(_) => false }
  let overflow32 = match a32 + six32 { Err(Overflow) => true, _ => false }
  let mul32 = match b32 * b32 { Ok(value) => u32.toInt(of: value) == 25, Err(_) => false }
  if (!(add32) || !(overflow32) || !(mul32) || !(a32 > b32)) {
    return 3
  }

  let negative: I32 = -7
  let three: I32 = 3
  let i32Min: I32 = -2147483648
  let minusOne: I32 = -1
  let div32 = match negative / three { Ok(value) => i32.toInt(of: value) == -2, Err(_) => false }
  let rem32 = match negative % three { Ok(value) => i32.toInt(of: value) == -1, Err(_) => false }
  let divOverflow32 = match i32Min / minusOne { Err(Overflow) => true, _ => false }
  let negOverflow32 = match -i32Min { Err(Overflow) => true, _ => false }
  if (!(div32)) { return 41 }
  if (!(rem32)) { return 42 }
  if (!(divOverflow32)) { return 43 }
  if (!(negOverflow32)) { return 44 }
  if (i32OrderCode(lesser: negative, greater: three) != 0) { return 45 }

  let uintMax: UInt = 9007199254740991
  let uintOne: UInt = 1
  let addOverflowUInt = match uintMax + uintOne { Err(Overflow) => true, _ => false }
  let subOverflowUInt = match uintOne - uintMax { Err(Overflow) => true, _ => false }
  if (!(addOverflowUInt) || !(subOverflowUInt) || !(uintMax > uintOne)) {
    return 5
  }

  // Fixed-width bridges remain representation primitives. Mixed arithmetic
  // and Int decimal conversion execute from ordinary Uno source on POSIX.
  let mixedAdd8 = match b8 + 7 { Ok(value) => value == 12, Err(_) => false }
  let mixedAdd16 = match 7 + b16 { Ok(value) => value == 12, Err(_) => false }
  let mixedSub32 = match a32 - 4294967280 { Ok(value) => value == 10, Err(_) => false }
  let mixedWidths = match three + b8 { Ok(value) => value == 8, Err(_) => false }
  if (!(mixedAdd8) || !(mixedAdd16) || !(mixedSub32) || !(mixedWidths)
    || !(b8 < 7) || !(7 > b16) || three == b8) {
    return 6
  }

  let rendered = `u8=${b8},u16=${b16},u32=${b32},i32=${negative},uint=${uintOne}`
  if (rendered != "u8=5,u16=5,u32=5,i32=-7,uint=1") {
    return 7
  }

  if (u8.toInt(of: b8) != 5
    || u16.toInt(of: b16) != 5
    || u32.toInt(of: b32) != 5
    || i32.toInt(of: three) != 3
    || uint.toInt(of: uintOne) != 1
    || int.toString(of: 0) != "0"
    || int.toString(of: -9007199254740991) != "-9007199254740991"
    || int.fromString(of: "9007199254740991") != Ok(9007199254740991)
    || int.fromString(of: "-9007199254740991") != Ok(-9007199254740991)
    || int.fromString(of: "9007199254740992") != Err(InvalidInt)
    || int.fromString(of: "-9007199254740992") != Err(InvalidInt)
    || int.fromString(of: "") != Err(InvalidInt)
    || int.fromString(of: "-") != Err(InvalidInt)
    || int.fromString(of: "+1") != Err(InvalidInt)
    || int.fromString(of: "1.0") != Err(InvalidInt)) {
    return 8
  }

  return 0
}
