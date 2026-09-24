import "uno:u8" as u8
import "uno:u16" as u16
import "uno:u32" as u32
import "uno:i32" as i32
import "uno:uint" as uint
import { OutOfRange, Overflow, DivisionByZero } from "uno:core"

export function main(): Int {
  let u8Zero: U8 = 0
  let u8One: U8 = 1
  let u8Two: U8 = 2
  let u8Max: U8 = 255
  if (u8.fromInt(of: -1) != Err(OutOfRange) || u8.fromInt(of: 256) != Err(OutOfRange) || u8.fromInt(of: 255) != Ok(u8Max) || u8.toInt(of: u8Max) != 255 || u8.toString(of: u8Max) != "255") {
    return 1
  }

  if (u8.add(left: u8Max, right: u8One) != Err(Overflow) || u8.sub(left: u8Zero, right: u8One) != Err(Overflow) || u8.mul(left: u8Max, right: u8Two) != Err(Overflow) || u8.div(left: u8One, right: u8Zero) != Err(DivisionByZero) || u8.rem(left: u8One, right: u8Zero) != Err(DivisionByZero) || u8.neg(of: u8Zero) != Ok(u8Zero) || u8.neg(of: u8One) != Err(Overflow)) {
    return 2
  }

  if (!u8.eq(left: u8One, right: u8One) || !u8.lt(left: u8One, right: u8Two) || !u8.le(left: u8One, right: u8One) || !u8.gt(left: u8Two, right: u8One) || !u8.ge(left: u8One, right: u8One)) {
    return 3
  }

  let u16Zero: U16 = 0
  let u16One: U16 = 1
  let u16Two: U16 = 2
  let u16Max: U16 = 65535
  if (u16.fromInt(of: -1) != Err(OutOfRange) || u16.fromInt(of: 65536) != Err(OutOfRange) || u16.fromInt(of: 65535) != Ok(u16Max) || u16.toInt(of: u16Max) != 65535 || u16.toString(of: u16Max) != "65535" || u16.add(left: u16Max, right: u16One) != Err(Overflow) || u16.sub(left: u16Zero, right: u16One) != Err(Overflow) || u16.mul(left: u16Max, right: u16Two) != Err(Overflow) || u16.div(left: u16One, right: u16Zero) != Err(DivisionByZero) || u16.rem(left: u16One, right: u16Zero) != Err(DivisionByZero) || u16.neg(of: u16Zero) != Ok(u16Zero) || u16.neg(of: u16One) != Err(Overflow)) {
    return 4
  }

  let u32Zero: U32 = 0
  let u32One: U32 = 1
  let u32Two: U32 = 2
  let u32Max: U32 = 4294967295
  if (u32.fromInt(of: -1) != Err(OutOfRange) || u32.fromInt(of: 4294967296) != Err(OutOfRange) || u32.fromInt(of: 4294967295) != Ok(u32Max) || u32.toInt(of: u32Max) != 4294967295 || u32.toString(of: u32Max) != "4294967295" || u32.add(left: u32Max, right: u32One) != Err(Overflow) || u32.sub(left: u32Zero, right: u32One) != Err(Overflow) || u32.mul(left: u32Max, right: u32Two) != Err(Overflow) || u32.div(left: u32One, right: u32Zero) != Err(DivisionByZero) || u32.rem(left: u32One, right: u32Zero) != Err(DivisionByZero) || u32.neg(of: u32Zero) != Ok(u32Zero) || u32.neg(of: u32One) != Err(Overflow)) {
    return 5
  }

  let i32Zero: I32 = 0
  let i32One: I32 = 1
  let i32Two: I32 = 2
  let i32Three: I32 = 3
  let i32MinusSeven: I32 = -7
  let i32Min: I32 = -2147483648
  let i32Max: I32 = 2147483647
  let i32MinusOne: I32 = -1
  let i32Minus46340: I32 = -46340
  let i32Minus46341: I32 = -46341
  let i32Division = match i32.div(left: i32MinusSeven, right: i32Three) {
    Ok(value) => i32.toInt(of: value) == -2,
    Err(_) => false,
  }
  let i32Remainder = match i32.rem(left: i32MinusSeven, right: i32Three) {
    Ok(value) => i32.toInt(of: value) == -1,
    Err(_) => false,
  }
  let i32Square = match i32.mul(left: i32Minus46340, right: i32Minus46340) {
    Ok(value) => i32.toInt(of: value) == 2147395600,
    Err(_) => false,
  }
  if (i32.fromInt(of: -2147483649) != Err(OutOfRange) || i32.fromInt(of: 2147483648) != Err(OutOfRange) || i32.fromInt(of: -2147483648) != Ok(i32Min) || i32.fromInt(of: 2147483647) != Ok(i32Max) || i32.toInt(of: i32Min) != -2147483648 || i32.toString(of: i32Min) != "-2147483648") {
    return 6
  }

  if (i32.add(left: i32Max, right: i32One) != Err(Overflow) || i32.sub(left: i32Min, right: i32One) != Err(Overflow) || i32.mul(left: i32Max, right: i32Two) != Err(Overflow) || i32.div(left: i32One, right: i32Zero) != Err(DivisionByZero) || i32.rem(left: i32One, right: i32Zero) != Err(DivisionByZero) || i32.div(left: i32Min, right: i32MinusOne) != Err(Overflow) || i32.rem(left: i32Min, right: i32MinusOne) != Ok(i32Zero) || i32.neg(of: i32Min) != Err(Overflow) || i32.mul(left: i32Min, right: i32MinusOne) != Err(Overflow) || i32.mul(left: i32Minus46341, right: i32Minus46341) != Err(Overflow) || !i32Square || !i32Division || !i32Remainder) {
    return 7
  }

  let uintZero: UInt = 0
  let uintOne: UInt = 1
  let uintTwo: UInt = 2
  let uintMax: UInt = 9007199254740991
  if (uint.fromInt(of: -1) != Err(OutOfRange) || uint.fromInt(of: 9007199254740991) != Ok(uintMax) || uint.from(of: 1) != Ok(uintOne) || uint.toInt(of: uintMax) != 9007199254740991 || uint.toString(of: uintMax) != "9007199254740991" || uint.add(left: uintMax, right: uintOne) != Err(Overflow) || uint.sub(left: uintZero, right: uintOne) != Err(Overflow) || uint.mul(left: uintMax, right: uintTwo) != Err(Overflow) || uint.div(left: uintOne, right: uintZero) != Err(DivisionByZero) || uint.rem(left: uintOne, right: uintZero) != Err(DivisionByZero) || uint.neg(of: uintZero) != Ok(uintZero) || uint.neg(of: uintOne) != Err(Overflow)) {
    return 8
  }

  return 0
}
