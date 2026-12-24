// Comprehensive verification suite for Track P5 core data structures & numerics:
// uno:vector, uno:bytes/builder, uno:u64, uno:i64, uno:bigint, uno:decimal.

import { Keep, Drop, Greater } from "uno:core"
import "uno:log" as log
import "uno:bytes" as bytes
import "uno:vector" as vector
import { type Vector, Popped, Empty, NonEmpty } from "uno:vector"
import "uno:bytes/builder" as byteBuilder
import {
  type =ByteBuilder,
  type =ByteBuilderStep,
  Appended,
  BuilderFailed,
  MeasuredByteBuilder,
  InvalidCapacity,
  LimitExceeded,
  ValueOutOfRange,
} from "uno:bytes/builder"
import "uno:u64" as u64
import { type U64 } from "uno:u64"
import "uno:i64" as i64
import { type I64 } from "uno:i64"
import "uno:bigint" as bigint
import {
  type BigInt,
  DivRem,
  Negative,
  Zero,
  ZeroValue,
  NonZeroValue,
  NegativeValue,
  NonNegativeValue,
} from "uno:bigint"
import "uno:decimal" as decimal
import {
  type Decimal,
  type DecimalError,
  type RoundingMode,
  HalfEven,
  HalfUp,
  HalfDown,
  Floor,
  Ceiling,
  Truncate,
  DivideByZero,
  ScaleOutOfRange,
} from "uno:decimal"

type TestFailure = TestFailure(message: String)

type Verdict =
  | Holds
  | Broken

function expect(condition: Verdict, label: String): Result<void, TestFailure> {
  if (condition == Broken) {
    return Err(TestFailure(message: `FAILED: ${label}`))
  }
  return Ok(void)
}

function add1(n: Int): Int {
  return match n + 1 {
    Ok(v) => v,
    Err(_) => n,
  }
}

function sub1(n: Int): Int {
  return match n - 1 {
    Ok(v) => v,
    Err(_) => n,
  }
}

function exactAdd(a: Int, b: Int): Int {
  return match a + b {
    Ok(v) => v,
    Err(_) => a,
  }
}

function exactMul(a: Int, b: Int): Int {
  return match a * b {
    Ok(v) => v,
    Err(_) => a,
  }
}

function exactRem(a: Int, b: Int): Int {
  return match a % b {
    Ok(v) => v,
    Err(_) => a,
  }
}

function pushRange(vec: Vector<Int>, current: Int, end: Int): Vector<Int> {
  if (current >= end) {
    return vec
  }
  return pushRange(
    vec: vector.push(onto: vec, item: current),
    current: add1(n: current),
    end: end,
  )
}

function popN(vec: Vector<Int>, remaining: Int): Result<Vector<Int>, TestFailure> {
  if (remaining <= 0) {
    return Ok(vec)
  }
  return match vector.pop(of: vec) {
    None => Err(TestFailure(message: "popN unexpected empty")),
    Some(Popped(_, rest)) => popN(vec: rest, remaining: sub1(n: remaining)),
  }
}

function verifyVectorSuite(): Result<void, TestFailure> {
  let emptyVec: Vector<Int> = vector.empty()
  try expect(condition: vector.length(of: emptyVec) == 0 ? Holds : Broken, label: "vec empty len")
  try expect(
    condition: match vector.isEmpty(of: emptyVec) { Empty => Holds, NonEmpty => Broken },
    label: "vec empty isEmpty",
  )
  try expect(condition: !vector.toBool(of: emptyVec) ? Holds : Broken, label: "vec empty toBool")
  try expect(
    condition: match vector.get(of: emptyVec, at: 0) { None => Holds, Some(_) => Broken },
    label: "vec empty get 0",
  )
  try expect(
    condition: match vector.pop(of: emptyVec) { None => Holds, Some(_) => Broken },
    label: "vec empty pop",
  )
  try expect(
    condition: match vector.set(in: emptyVec, at: 0, value: 9) { Err(_) => Holds, Ok(_) => Broken },
    label: "vec empty set err",
  )

  // Build 4100 elements crossing 16, 256, and 4096 radix-16 trie levels.
  let v4100 = pushRange(vec: emptyVec, current: 0, end: 4100)
  try expect(condition: vector.length(of: v4100) == 4100 ? Holds : Broken, label: "vec 4100 len")
  try expect(
    condition: match vector.isEmpty(of: v4100) { NonEmpty => Holds, Empty => Broken },
    label: "vec 4100 nonEmpty",
  )
  try expect(condition: vector.toBool(of: v4100) ? Holds : Broken, label: "vec 4100 toBool")

  // Spot check all radix boundaries and out-of-bounds indices.
  try expect(condition: vector.get(of: v4100, at: 0) == Some(0) ? Holds : Broken, label: "vec get 0")
  try expect(condition: vector.get(of: v4100, at: 15) == Some(15) ? Holds : Broken, label: "vec get 15")
  try expect(condition: vector.get(of: v4100, at: 16) == Some(16) ? Holds : Broken, label: "vec get 16")
  try expect(condition: vector.get(of: v4100, at: 255) == Some(255) ? Holds : Broken, label: "vec get 255")
  try expect(condition: vector.get(of: v4100, at: 256) == Some(256) ? Holds : Broken, label: "vec get 256")
  try expect(condition: vector.get(of: v4100, at: 1024) == Some(1024) ? Holds : Broken, label: "vec get 1024")
  try expect(condition: vector.get(of: v4100, at: 4095) == Some(4095) ? Holds : Broken, label: "vec get 4095")
  try expect(condition: vector.get(of: v4100, at: 4096) == Some(4096) ? Holds : Broken, label: "vec get 4096")
  try expect(condition: vector.get(of: v4100, at: 4099) == Some(4099) ? Holds : Broken, label: "vec get 4099")
  try expect(condition: vector.get(of: v4100, at: -1) == None ? Holds : Broken, label: "vec get -1")
  try expect(condition: vector.get(of: v4100, at: 4100) == None ? Holds : Broken, label: "vec get 4100")

  // Verify sum via fold: 0 + 1 + ... + 4099 = 4099 * 4100 / 2 = 8402950.
  let sum4100 = vector.fold(
    over: v4100,
    from: 0,
    with: (acc, item) => exactAdd(a: acc, b: item),
  )
  try expect(condition: sum4100 == 8402950 ? Holds : Broken, label: "vec fold sum 4100")

  // Structural sharing & immutability on set.
  let vUpdated = match vector.set(in: v4100, at: 4097, value: 99999) {
    Ok(updated) => updated,
    Err(_) => try Err(TestFailure(message: "vec set 4097 failed")),
  }
  try expect(condition: vector.get(of: v4100, at: 4097) == Some(4097) ? Holds : Broken, label: "vec original unchanged")
  try expect(condition: vector.get(of: vUpdated, at: 4097) == Some(99999) ? Holds : Broken, label: "vec updated changed")
  try expect(condition: vector.get(of: vUpdated, at: 4096) == Some(4096) ? Holds : Broken, label: "vec neighbor intact")
  try expect(
    condition: match vector.set(in: v4100, at: -5, value: 1) { Err(_) => Holds, Ok(_) => Broken },
    label: "vec set negative err",
  )
  try expect(
    condition: match vector.set(in: v4100, at: 4100, value: 1) { Err(_) => Holds, Ok(_) => Broken },
    label: "vec set oob err",
  )

  // Pop across radix boundaries (4100 -> 4096 -> 256 -> 16 -> 15 -> 0) and canonical equality.
  let poppedTo20 = try popN(vec: v4100, remaining: 4080)
  let fresh20 = vector.fromList(items: [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19])
  try expect(condition: vector.length(of: poppedTo20) == 20 ? Holds : Broken, label: "vec pop len 20")
  try expect(condition: poppedTo20 == fresh20 ? Holds : Broken, label: "vec canonical shape after pop 20")
  let poppedTo15 = try popN(vec: poppedTo20, remaining: 5)
  let fresh15 = pushRange(vec: emptyVec, current: 0, end: 15)
  try expect(condition: poppedTo15 == fresh15 ? Holds : Broken, label: "vec canonical shape after pop 15")
  let poppedTo0 = try popN(vec: poppedTo15, remaining: 15)
  try expect(condition: poppedTo0 == emptyVec ? Holds : Broken, label: "vec pop all to empty")

  // Slice crossing multiple subtrees, concat, toList/fromList roundtrip.
  let sliced = vector.slice(of: v4100, from: 4088, to: 4100)
  try expect(condition: vector.length(of: sliced) == 12 ? Holds : Broken, label: "vec slice len")
  try expect(
    condition: vector.toList(of: sliced) == [4088, 4089, 4090, 4091, 4092, 4093, 4094, 4095, 4096, 4097, 4098, 4099] ? Holds : Broken,
    label: "vec slice exact order across 4096 boundary",
  )
  try expect(
    condition: vector.length(of: vector.slice(of: v4100, from: 500, to: 400)) == 0 ? Holds : Broken,
    label: "vec empty inverted slice",
  )
  let clamped = vector.slice(of: fresh15, from: -10, to: 100)
  try expect(condition: clamped == fresh15 ? Holds : Broken, label: "vec clamped full slice")

  let joined = vector.concat(
    left: vector.fromList(items: [1, 2, 3]),
    right: vector.fromList(items: [4, 5, 6, 7]),
  )
  try expect(
    condition: vector.toList(of: joined) == [1, 2, 3, 4, 5, 6, 7] ? Holds : Broken,
    label: "vec concat",
  )

  // map, filter (Keep/Drop), findIndex.
  let doubled = vector.map(over: joined, transform: (x) => exactMul(a: x, b: 2))
  try expect(
    condition: vector.toList(of: doubled) == [2, 4, 6, 8, 10, 12, 14] ? Holds : Broken,
    label: "vec map",
  )
  let evens = vector.filter(
    over: joined,
    where: (x) => exactRem(a: x, b: 2) == 0 ? Keep : Drop,
  )
  try expect(condition: vector.toList(of: evens) == [2, 4, 6] ? Holds : Broken, label: "vec filter")
  let foundIdx = vector.findIndex(
    in: v4100,
    where: (x) => x == 4097 ? Keep : Drop,
  )
  try expect(condition: foundIdx == Some(4097) ? Holds : Broken, label: "vec findIndex found")
  let missingIdx = vector.findIndex(
    in: v4100,
    where: (x) => x == 9999 ? Keep : Drop,
  )
  try expect(condition: missingIdx == None ? Holds : Broken, label: "vec findIndex missing")

  log.info(message: `vector: ok len=${vector.length(of: v4100)} sum=${sum4100}`)
  return Ok(void)
}

function unwrapStep(step: =ByteBuilderStep, label: String): Result<=ByteBuilder, TestFailure> {
  return Ok(match step {
    Appended(=b) => b,
    BuilderFailed(=b, _) => {
      byteBuilder.discard(builder: b)
      produce try Err(TestFailure(message: `ByteBuilder unexpected failure: ${label}`))
    },
  })
}

function appendRepeatedU8(
  builder: =ByteBuilder,
  current: Int,
  end: Int,
): Result<=ByteBuilder, TestFailure> {
  if (current >= end) {
    return Ok(builder)
  }
  let =next = try unwrapStep(
    step: byteBuilder.appendU8(builder: builder, value: exactRem(a: current, b: 256)),
    label: "appendRepeatedU8",
  )
  return appendRepeatedU8(builder: next, current: add1(n: current), end: end)
}

function verifyByteBuilderSuite(): Result<void, TestFailure> {
  // Invalid capacity rejections.
  try expect(
    condition: match byteBuilder.create(maximumBytes: -1) {
      Err(InvalidCapacity) => Holds,
      Ok(=b) => {
        byteBuilder.discard(builder: b)
        produce Broken
      },
      Err(_) => Broken,
    },
    label: "bb negative cap",
  )
  try expect(
    condition: match byteBuilder.create(maximumBytes: 67108865) {
      Err(InvalidCapacity) => Holds,
      Ok(=b) => {
        byteBuilder.discard(builder: b)
        produce Broken
      },
      Err(_) => Broken,
    },
    label: "bb over 64MiB cap",
  )

  // Write all integer endian formats + UTF-8 + raw bytes.
  let u64Val = match u64.fromHex(of: "0123456789abcdef") {
    Ok(v) => v,
    Err(_) => try Err(TestFailure(message: "bb u64 hex")),
  }
  let i64Val = match i64.fromString(of: "-1234567890123456789") {
    Ok(v) => v,
    Err(_) => try Err(TestFailure(message: "bb i64 dec")),
  }

  let =b0 = match byteBuilder.create(maximumBytes: 1024) {
    Ok(=b) => b,
    Err(_) => try Err(TestFailure(message: "bb create 1024")),
  }
  let =b1 = try unwrapStep(step: byteBuilder.appendU8(builder: b0, value: 171), label: "u8")
  let =b2 = try unwrapStep(step: byteBuilder.appendU16Be(builder: b1, value: 4660), label: "u16be")
  let =b3 = try unwrapStep(step: byteBuilder.appendU16Le(builder: b2, value: 4660), label: "u16le")
  let =b4 = try unwrapStep(step: byteBuilder.appendU32Be(builder: b3, value: 305419896), label: "u32be")
  let =b5 = try unwrapStep(step: byteBuilder.appendU32Le(builder: b4, value: 305419896), label: "u32le")
  let =b6 = try unwrapStep(step: byteBuilder.appendI32Be(builder: b5, value: -1), label: "i32be")
  let =b7 = try unwrapStep(step: byteBuilder.appendI32Le(builder: b6, value: -2), label: "i32le")
  let =b8 = try unwrapStep(step: byteBuilder.appendU64Be(builder: b7, value: u64Val), label: "u64be")
  let =b9 = try unwrapStep(step: byteBuilder.appendU64Le(builder: b8, value: u64Val), label: "u64le")
  let =b10 = try unwrapStep(step: byteBuilder.appendI64Be(builder: b9, value: i64Val), label: "i64be")
  let =b11 = try unwrapStep(step: byteBuilder.appendI64Le(builder: b10, value: i64Val), label: "i64le")
  let =b12 = try unwrapStep(step: byteBuilder.appendUtf8(builder: b11, text: "uno!"), label: "utf8")
  let MeasuredByteBuilder(=b13, measuredLen) = byteBuilder.measure(builder: b12)
  // Out-of-range scalar rejected without losing builder state.
  let =b14 = match byteBuilder.appendU8(builder: b13, value: 256) {
    BuilderFailed(=b, ValueOutOfRange) => b,
    Appended(=b) => {
      byteBuilder.discard(builder: b)
      produce try Err(TestFailure(message: "bb should reject u8=256"))
    },
    BuilderFailed(=b, _) => {
      byteBuilder.discard(builder: b)
      produce try Err(TestFailure(message: "bb wrong error for u8=256"))
    },
  }
  let out = byteBuilder.finish(builder: b14)
  // Expected: 1 + 2 + 2 + 4 + 4 + 4 + 4 + 8 + 8 + 8 + 8 + 4 = 57 bytes.
  try expect(condition: measuredLen == 57 ? Holds : Broken, label: "bb measure 57")
  try expect(condition: bytes.length(of: out) == 57 ? Holds : Broken, label: "bb finish len 57")
  try expect(condition: bytes.readU8(of: out, at: 0) == Ok(171) ? Holds : Broken, label: "bb byte 0")
  try expect(condition: bytes.readI32Be(of: out, at: 13) == Ok(-1) ? Holds : Broken, label: "bb i32be -1")

  // Round-trip U64 BE/LE and I64 BE/LE from assembled buffer!
  let rtU64Be = u64.fromBytesBe(of: bytes.slice(of: out, from: 21, to: 29))
  let rtU64Le = u64.fromBytesLe(of: bytes.slice(of: out, from: 29, to: 37))
  let rtI64Be = i64.fromBytesBe(of: bytes.slice(of: out, from: 37, to: 45))
  let rtI64Le = i64.fromBytesLe(of: bytes.slice(of: out, from: 45, to: 53))
  try expect(condition: rtU64Be == Ok(u64Val) ? Holds : Broken, label: "bb roundtrip u64Be")
  try expect(condition: rtU64Le == Ok(u64Val) ? Holds : Broken, label: "bb roundtrip u64Le")
  try expect(condition: rtI64Be == Ok(i64Val) ? Holds : Broken, label: "bb roundtrip i64Be")
  try expect(condition: rtI64Le == Ok(i64Val) ? Holds : Broken, label: "bb roundtrip i64Le")
  try expect(
    condition: bytes.toUtf8(of: bytes.slice(of: out, from: 53, to: 57)) == Some("uno!") ? Holds : Broken,
    label: "bb roundtrip utf8",
  )

  // LimitExceeded check (including appendUtf8 pre-allocation check) + discard check.
  let =lim0 = match byteBuilder.create(maximumBytes: 4) {
    Ok(=b) => b,
    Err(_) => try Err(TestFailure(message: "bb create 4")),
  }
  let =lim1 = try unwrapStep(step: byteBuilder.appendUtf8(builder: lim0, text: "abc"), label: "lim abc")
  let =lim2 = match byteBuilder.appendUtf8(builder: lim1, text: "de") {
    BuilderFailed(=b, LimitExceeded) => b,
    Appended(=b) => {
      byteBuilder.discard(builder: b)
      produce try Err(TestFailure(message: "bb expected LimitExceeded"))
    },
    BuilderFailed(=b, _) => {
      byteBuilder.discard(builder: b)
      produce try Err(TestFailure(message: "bb expected LimitExceeded error"))
    },
  }
  let limOut = byteBuilder.finish(builder: lim2)
  try expect(condition: bytes.toUtf8(of: limOut) == Some("abc") ? Holds : Broken, label: "bb state intact after LimitExceeded")

  // Flush threshold stress: 600 single-byte appends (crosses 256-byte pending flush twice).
  let =big0 = match byteBuilder.create(maximumBytes: 1000) {
    Ok(=b) => b,
    Err(_) => try Err(TestFailure(message: "bb create 1000")),
  }
  let =big1 = try appendRepeatedU8(builder: big0, current: 0, end: 600)
  let bigOut = byteBuilder.finish(builder: big1)
  try expect(condition: bytes.length(of: bigOut) == 600 ? Holds : Broken, label: "bb 600 bytes len")
  try expect(condition: bytes.readU8(of: bigOut, at: 0) == Ok(0) ? Holds : Broken, label: "bb 600 byte 0")
  try expect(condition: bytes.readU8(of: bigOut, at: 255) == Ok(255) ? Holds : Broken, label: "bb 600 byte 255")
  try expect(condition: bytes.readU8(of: bigOut, at: 599) == Ok(87) ? Holds : Broken, label: "bb 600 byte 599")

  // Explicit discard path.
  let =disc0 = match byteBuilder.create(maximumBytes: 16) {
    Ok(=b) => b,
    Err(_) => try Err(TestFailure(message: "bb create discard")),
  }
  let =disc1 = try unwrapStep(step: byteBuilder.appendU32Be(builder: disc0, value: 42), label: "disc u32")
  byteBuilder.discard(builder: disc1)

  log.info(message: `byte_builder: ok out=${bytes.length(of: out)} big=${bytes.length(of: bigOut)}`)
  return Ok(void)
}

function mustU64(text: String): Result<U64, TestFailure> {
  return Ok(match u64.fromString(of: text) {
    Ok(v) => v,
    Err(_) => try Err(TestFailure(message: `bad u64 literal: ${text}`)),
  })
}

function mustI64(text: String): Result<I64, TestFailure> {
  return Ok(match i64.fromString(of: text) {
    Ok(v) => v,
    Err(_) => try Err(TestFailure(message: `bad i64 literal: ${text}`)),
  })
}

function verifyU64I64Suite(): Result<void, TestFailure> {
  // Boundary strings and exact roundtrips.
  try expect(condition: u64.toString(of: u64.zero) == "0" ? Holds : Broken, label: "u64 0")
  try expect(condition: u64.toString(of: u64.one) == "1" ? Holds : Broken, label: "u64 1")
  try expect(
    condition: u64.toString(of: u64.maxValue) == "18446744073709551615" ? Holds : Broken,
    label: "u64 max dec",
  )
  try expect(
    condition: u64.toHex(of: u64.maxValue) == "ffffffffffffffff" ? Holds : Broken,
    label: "u64 max hex",
  )
  try expect(
    condition: u64.fromString(of: "18446744073709551615") == Ok(u64.maxValue) ? Holds : Broken,
    label: "u64 parse max",
  )
  try expect(
    condition: match u64.fromString(of: "18446744073709551616") { Err(_) => Holds, Ok(_) => Broken },
    label: "u64 parse max+1 err",
  )
  try expect(
    condition: u64.fromHex(of: "0xdeadbeefcafebabe") == u64.fromHex(of: "DEADBEEFCAFEBABE") ? Holds : Broken,
    label: "u64 hex prefix case",
  )

  // 2^32 - 1, 2^32, 2^53 - 1, 2^53 boundaries.
  let two32m1 = try mustU64(text: "4294967295")
  let two32 = try mustU64(text: "4294967296")
  let maxSafe = try mustU64(text: "9007199254740991")
  let overSafe = try mustU64(text: "9007199254740992")
  try expect(condition: u64.add(left: two32m1, right: u64.one) == Ok(two32) ? Holds : Broken, label: "u64 2^32-1 + 1")
  try expect(condition: u64.toInt(of: maxSafe) == Ok(9007199254740991) ? Holds : Broken, label: "u64 maxSafe toInt")
  try expect(
    condition: match u64.toInt(of: overSafe) { Err(_) => Holds, Ok(_) => Broken },
    label: "u64 overSafe toInt err",
  )
  try expect(
    condition: match u64.fromInt(of: -1) { Err(_) => Holds, Ok(_) => Broken },
    label: "u64 fromInt -1 err",
  )

  // Wrapping & checked U64 arithmetic.
  try expect(
    condition: u64.wrappingAdd(left: u64.maxValue, right: u64.one) == u64.zero ? Holds : Broken,
    label: "u64 wrap add",
  )
  try expect(
    condition: u64.wrappingSub(left: u64.zero, right: u64.one) == u64.maxValue ? Holds : Broken,
    label: "u64 wrap sub",
  )
  try expect(
    condition: match u64.add(left: u64.maxValue, right: u64.one) { Err(Overflow) => Holds, _ => Broken },
    label: "u64 checked add overflow",
  )
  try expect(
    condition: match u64.sub(left: u64.zero, right: u64.one) { Err(Overflow) => Holds, _ => Broken },
    label: "u64 checked sub overflow",
  )
  try expect(
    condition: match u64.div(left: u64.one, right: u64.zero) { Err(DivisionByZero) => Holds, _ => Broken },
    label: "u64 div zero",
  )

  let uA = try mustU64(text: "12345678901234567890")
  let uB = try mustU64(text: "9876543210987")
  let uMulWrap = u64.wrappingMul(left: uA, right: uB)
  let uDiv = match u64.div(left: uA, right: uB) { Ok(v) => v, Err(_) => try Err(TestFailure(message: "u64 div")) }
  let uRem = match u64.rem(left: uA, right: uB) { Ok(v) => v, Err(_) => try Err(TestFailure(message: "u64 rem")) }
  try expect(
    condition: u64.toString(of: uMulWrap) == "3629244635401947334" ? Holds : Broken,
    label: "u64 wrap mul exact oracle",
  )
  try expect(
    condition: u64.toString(of: uDiv) == "1249999" ? Holds : Broken,
    label: "u64 div exact oracle",
  )
  try expect(
    condition: u64.toString(of: uRem) == "9764044028877" ? Holds : Broken,
    label: "u64 rem exact oracle",
  )
  try expect(
    condition: u64.add(
      left: match u64.mul(left: uDiv, right: uB) { Ok(v) => v, Err(_) => try Err(TestFailure(message: "u64 mul check")) },
      right: uRem,
    ) == Ok(uA) ? Holds : Broken,
    label: "u64 div/rem identity",
  )
  try expect(
    condition: match u64.mul(left: uA, right: uB) { Err(Overflow) => Holds, _ => Broken },
    label: "u64 checked mul overflow",
  )

  // Bitwise, shifts, rotates, clz/ctz/popCount.
  let pat = match u64.fromHex(of: "f00000000000000f") { Ok(v) => v, Err(_) => try Err(TestFailure(message: "pat")) }
  let shl4 = match u64.shiftLeft(of: pat, by: 4) { Ok(v) => v, Err(_) => try Err(TestFailure(message: "shl4")) }
  let shr4 = match u64.logicalShiftRight(of: pat, by: 4) { Ok(v) => v, Err(_) => try Err(TestFailure(message: "shr4")) }
  let rotl4 = match u64.rotateLeft(of: pat, by: 4) { Ok(v) => v, Err(_) => try Err(TestFailure(message: "rotl4")) }
  let rotr4 = match u64.rotateRight(of: pat, by: 4) { Ok(v) => v, Err(_) => try Err(TestFailure(message: "rotr4")) }
  try expect(condition: u64.toHex(of: shl4) == "f0" ? Holds : Broken, label: "u64 shl 4")
  try expect(condition: u64.toHex(of: shr4) == "f00000000000000" ? Holds : Broken, label: "u64 shr 4")
  try expect(condition: u64.toHex(of: rotl4) == "ff" ? Holds : Broken, label: "u64 rotl 4")
  try expect(condition: u64.toHex(of: rotr4) == "ff00000000000000" ? Holds : Broken, label: "u64 rotr 4")
  try expect(condition: u64.leadingZeros(of: u64.zero) == 64 ? Holds : Broken, label: "u64 clz 0")
  try expect(condition: u64.trailingZeros(of: u64.zero) == 64 ? Holds : Broken, label: "u64 ctz 0")
  try expect(condition: u64.leadingZeros(of: two32) == 31 ? Holds : Broken, label: "u64 clz 2^32")
  try expect(condition: u64.trailingZeros(of: two32) == 32 ? Holds : Broken, label: "u64 ctz 2^32")
  try expect(condition: u64.popCount(of: pat) == 8 ? Holds : Broken, label: "u64 popCount pat")
  try expect(condition: u64.popCount(of: u64.maxValue) == 64 ? Holds : Broken, label: "u64 popCount max")
  try expect(
    condition: match u64.shiftLeft(of: u64.one, by: 64) { Err(_) => Holds, Ok(_) => Broken },
    label: "u64 shl 64 err",
  )
  try expect(
    condition: match u64.shiftLeft(of: u64.one, by: -1) { Err(_) => Holds, Ok(_) => Broken },
    label: "u64 shl -1 err",
  )

  // I64 boundaries & signed overflow traps (MIN / -1, MIN % -1, -MIN).
  try expect(
    condition: i64.toString(of: i64.minValue) == "-9223372036854775808" ? Holds : Broken,
    label: "i64 min str",
  )
  try expect(
    condition: i64.toString(of: i64.maxValue) == "9223372036854775807" ? Holds : Broken,
    label: "i64 max str",
  )
  try expect(
    condition: i64.fromString(of: "-9223372036854775808") == Ok(i64.minValue) ? Holds : Broken,
    label: "i64 parse min",
  )
  try expect(
    condition: i64.fromString(of: "9223372036854775807") == Ok(i64.maxValue) ? Holds : Broken,
    label: "i64 parse max",
  )
  try expect(
    condition: match i64.fromString(of: "9223372036854775808") { Err(_) => Holds, Ok(_) => Broken },
    label: "i64 parse max+1 err",
  )
  try expect(
    condition: match i64.fromString(of: "-9223372036854775809") { Err(_) => Holds, Ok(_) => Broken },
    label: "i64 parse min-1 err",
  )

  let negOne = i64.fromInt(of: -1)
  try expect(
    condition: match i64.div(left: i64.minValue, right: negOne) { Err(Overflow) => Holds, _ => Broken },
    label: "i64 MIN / -1 overflow",
  )
  try expect(
    condition: match i64.rem(left: i64.minValue, right: negOne) { Err(Overflow) => Holds, _ => Broken },
    label: "i64 MIN % -1 overflow",
  )
  try expect(
    condition: match i64.neg(of: i64.minValue) { Err(Overflow) => Holds, _ => Broken },
    label: "i64 -MIN overflow",
  )
  try expect(
    condition: match i64.add(left: i64.maxValue, right: i64.one) { Err(Overflow) => Holds, _ => Broken },
    label: "i64 MAX + 1 overflow",
  )
  try expect(
    condition: match i64.sub(left: i64.minValue, right: i64.one) { Err(Overflow) => Holds, _ => Broken },
    label: "i64 MIN - 1 overflow",
  )
  try expect(
    condition: i64.lt(left: i64.minValue, right: i64.zero) && i64.gt(left: i64.maxValue, right: i64.zero) ? Holds : Broken,
    label: "i64 signed ordering",
  )

  // Arithmetic shift right on negative values.
  let asrMin1 = match i64.arithmeticShiftRight(of: i64.minValue, by: 1) {
    Ok(v) => v,
    Err(_) => try Err(TestFailure(message: "asr min 1")),
  }
  let asrMin63 = match i64.arithmeticShiftRight(of: i64.minValue, by: 63) {
    Ok(v) => v,
    Err(_) => try Err(TestFailure(message: "asr min 63")),
  }
  try expect(
    condition: i64.toString(of: asrMin1) == "-4611686018427387904" ? Holds : Broken,
    label: "i64 asr MIN >> 1",
  )
  try expect(condition: i64.eq(left: asrMin63, right: negOne) ? Holds : Broken, label: "i64 asr MIN >> 63 == -1")

  // Safe Int boundary for I64.
  let minSafeI64 = i64.fromInt(of: -9007199254740991)
  let belowSafeI64 = try mustI64(text: "-9007199254740992")
  try expect(condition: i64.toInt(of: minSafeI64) == Ok(-9007199254740991) ? Holds : Broken, label: "i64 minSafe toInt")
  try expect(
    condition: match i64.toInt(of: belowSafeI64) { Err(_) => Holds, Ok(_) => Broken },
    label: "i64 belowSafe toInt err",
  )

  // Signed div/rem with negative operands (oracle assertions).
  let iDiv = match i64.div(left: try mustI64(text: "-1000000000000000007"), right: try mustI64(text: "1234567")) {
    Ok(v) => v,
    Err(_) => try Err(TestFailure(message: "i64 div")),
  }
  let iRem = match i64.rem(left: try mustI64(text: "-1000000000000000007"), right: try mustI64(text: "1234567")) {
    Ok(v) => v,
    Err(_) => try Err(TestFailure(message: "i64 rem")),
  }
  try expect(condition: i64.toString(of: iDiv) == "-810000591300" ? Holds : Broken, label: "i64 div exact oracle")
  try expect(condition: i64.toString(of: iRem) == "-532907" ? Holds : Broken, label: "i64 rem exact oracle")

  log.info(message: `u64_i64: ok`)
  return Ok(void)
}

function mustBig(text: String): Result<BigInt, TestFailure> {
  return Ok(match bigint.fromString(of: text) {
    Ok(v) => v,
    Err(_) => try Err(TestFailure(message: `bad bigint literal: ${text}`)),
  })
}

function mustBigHex(text: String): Result<BigInt, TestFailure> {
  return Ok(match bigint.fromHex(of: text) {
    Ok(v) => v,
    Err(_) => try Err(TestFailure(message: `bad bigint hex literal: ${text}`)),
  })
}

function verifyBigIntSuite(): Result<void, TestFailure> {
  // Conversions and sign/zero/negative ADTs.
  try expect(
    condition: match bigint.isZero(of: bigint.zero) { ZeroValue => Holds, NonZeroValue => Broken },
    label: "big 0 isZero",
  )
  try expect(
    condition: match bigint.sign(of: bigint.zero) { Zero => Holds, _ => Broken },
    label: "big 0 sign",
  )
  try expect(
    condition: match bigint.sign(of: bigint.fromInt(of: -5)) { Negative => Holds, _ => Broken },
    label: "big -5 sign",
  )
  try expect(
    condition: match bigint.isNegative(of: bigint.fromInt(of: -5)) { NegativeValue => Holds, NonNegativeValue => Broken },
    label: "big -5 isNeg",
  )
  try expect(
    condition: match bigint.isNegative(of: bigint.zero) { NonNegativeValue => Holds, NegativeValue => Broken },
    label: "big 0 nonNeg",
  )
  try expect(
    condition: bigint.toString(of: bigint.fromU64(of: u64.maxValue)) == "18446744073709551615" ? Holds : Broken,
    label: "big fromU64 max",
  )
  try expect(
    condition: bigint.toString(of: bigint.fromI64(of: i64.minValue)) == "-9223372036854775808" ? Holds : Broken,
    label: "big fromI64 min",
  )
  try expect(
    condition: bigint.toInt(of: bigint.fromInt(of: -9007199254740991)) == Ok(-9007199254740991) ? Holds : Broken,
    label: "big toInt minSafe",
  )
  try expect(
    condition: match bigint.toInt(of: try mustBig(text: "9007199254740992")) { Err(_) => Holds, Ok(_) => Broken },
    label: "big toInt overflow",
  )

  // 256-bit operands & oracle assertions.
  let a256 = try mustBigHex(text: "0xdeadbeefcafebabe0123456789abcdef112233445566778899aabbccddeeff01")
  let b256 = try mustBigHex(text: "-0x7fedcba987654321fedcba987654321000112233445566778899aabbccddeeff")
  try expect(
    condition: bigint.toHex(of: a256) == "deadbeefcafebabe0123456789abcdef112233445566778899aabbccddeeff01" ? Holds : Broken,
    label: "big 256 hex roundtrip",
  )
  try expect(
    condition: bigint.fromString(of: bigint.toString(of: a256)) == Ok(a256) ? Holds : Broken,
    label: "big 256 dec roundtrip",
  )

  let sum256 = bigint.add(left: a256, right: b256)
  let diff256 = bigint.sub(left: a256, right: b256)
  let prod256 = bigint.mul(left: a256, right: b256)
  let and256 = bigint.bitAnd(left: a256, right: b256)
  let or256 = bigint.bitOr(left: a256, right: b256)
  let xor256 = bigint.bitXor(left: a256, right: b256)
  let negAnd = bigint.bitAnd(left: bigint.neg(of: a256), right: b256)
  let negShr = match bigint.shiftRight(of: b256, by: 37) { Ok(v) => v, Err(_) => try Err(TestFailure(message: "big shr")) }
  let shl73 = match bigint.shiftLeft(of: a256, by: 73) { Ok(v) => v, Err(_) => try Err(TestFailure(message: "big shl")) }

  try expect(
    condition: bigint.toString(of: sum256) == "42856554574877305017609814792793105916511472027288143457940490092831143170050" ? Holds : Broken,
    label: "big sum256 exact",
  )
  try expect(
    condition: bigint.toString(of: diff256) == "158584314873728324789610797169471770904249792521023607964234720981735330082304" ? Holds : Broken,
    label: "big diff256 exact",
  )
  try expect(
    condition: bigint.toString(of: prod256) == "-5828075163485093479863295737595648670910476279718234233196716390784891872089371868233261038799364928280324752999039348219570818218221332578017111049236479" ? Holds : Broken,
    label: "big prod256 exact",
  )
  try expect(
    condition: bigint.toString(of: and256) == "57896405404310531115650324688454225051329346089191416748527689326364037615873" ? Holds : Broken,
    label: "big and256 exact",
  )
  try expect(
    condition: bigint.toString(of: or256) == "-15039850829433226098040509895661119134817874061903273290587199233532894445823" ? Holds : Broken,
    label: "big or256 exact",
  )
  try expect(
    condition: bigint.toString(of: xor256) == "-72936256233743757213690834584115344186147220151094690039114888559896932061696" ? Holds : Broken,
    label: "big xor256 exact",
  )
  try expect(
    condition: bigint.toString(of: negAnd) == "-115760285553736041001650815876793557545198506336059149001674804770816131071999" ? Holds : Broken,
    label: "big negAnd exact",
  )
  try expect(
    condition: bigint.toString(of: negShr) == "-421015139359409730866904219061975400064469142284853531259775012182" ? Holds : Broken,
    label: "big negShr exact",
  )
  try expect(
    condition: bigint.toHex(of: shl73) == "1bd5b7ddf95fd757c02468acf13579bde22446688aaccef1133557799bbddfe02000000000000000000" ? Holds : Broken,
    label: "big shl73 exact",
  )

  // 1024-bit power, division, and GCD!
  let p1024 = match bigint.pow(base: bigint.fromInt(of: 2), exponent: 1024) {
    Ok(v) => v,
    Err(_) => try Err(TestFailure(message: "pow 2^1024")),
  }
  let bigDividend = bigint.sub(left: p1024, right: bigint.fromInt(of: 12345))
  let bigDivisor = bigint.add(
    left: match bigint.pow(base: bigint.fromInt(of: 3), exponent: 300) { Ok(v) => v, Err(_) => try Err(TestFailure(message: "3^300")) },
    right: bigint.fromInt(of: 777),
  )
  let DivRem(bigQ, bigR) = match bigint.divRem(left: bigDividend, right: bigDivisor) {
    Ok(pair) => pair,
    Err(_) => try Err(TestFailure(message: "big 1024 divRem")),
  }
  try expect(
    condition: bigint.toString(of: bigQ) == "1313225006571021636246153133450560191807579022061106288543732430362115751163011863695712464223706073128392052918362634371329316220661149925611248535769315495683459390" ? Holds : Broken,
    label: "big 1024 q exact",
  )
  try expect(
    condition: bigint.toString(of: bigR) == "28464218331561900326368069904109976510086957167889686354332670350829143734059367145659759447776699943636542038865795144211080681693526617979451" ? Holds : Broken,
    label: "big 1024 r exact",
  )
  try expect(
    condition: bigint.eq(
      left: bigint.add(left: bigint.mul(left: bigQ, right: bigDivisor), right: bigR),
      right: bigDividend,
    ) ? Holds : Broken,
    label: "big 1024 divRem identity",
  )

  // Negative dividend & Knuth qHat correction stress test.
  let negDiv = match bigint.divRem(left: bigint.neg(of: bigDividend), right: bigDivisor) {
    Ok(pair) => pair,
    Err(_) => try Err(TestFailure(message: "big neg divRem")),
  }
  try expect(
    condition: bigint.eq(left: negDiv.quotient, right: bigint.neg(of: bigQ))
      && bigint.eq(left: negDiv.remainder, right: bigint.neg(of: bigR)) ? Holds : Broken,
    label: "big truncating neg divRem",
  )
  try expect(
    condition: match bigint.div(left: a256, right: bigint.zero) { Err(DivisionByZero) => Holds, _ => Broken },
    label: "big div by zero",
  )

  let knuthA = try mustBigHex(text: "0x7fffffffffff000000000000")
  let knuthB = try mustBigHex(text: "0x800000ffffff")
  let DivRem(knuthQ, knuthR) = match bigint.divRem(left: knuthA, right: knuthB) {
    Ok(pair) => pair,
    Err(_) => try Err(TestFailure(message: "knuth stress")),
  }
  try expect(condition: bigint.toHex(of: knuthQ) == "fffffe000003" ? Holds : Broken, label: "big knuth q exact")
  try expect(condition: bigint.toHex(of: knuthR) == "7ffffb000003" ? Holds : Broken, label: "big knuth r exact")

  // GCD test with known factor.
  let factor = try mustBig(text: "98765432109876543210987654321")
  let g1 = bigint.mul(left: factor, right: try mustBig(text: "1000000007"))
  let g2 = bigint.mul(left: bigint.neg(of: factor), right: try mustBig(text: "1000000009"))
  let gRes = bigint.gcd(left: g1, right: g2)
  try expect(condition: bigint.eq(left: gRes, right: factor) ? Holds : Broken, label: "big gcd")

  // Regression: strictly tail-recursive limb ops at 96,000 bits & full 1,048,576 bits!
  let big96k = match bigint.shiftLeft(of: bigint.one, by: 96000) {
    Ok(v) => v,
    Err(_) => try Err(TestFailure(message: "shl 96000")),
  }
  let big96kPlus1 = bigint.add(left: big96k, right: bigint.one)
  try expect(
    condition: bigint.eq(left: bigint.sub(left: big96kPlus1, right: big96k), right: bigint.one) ? Holds : Broken,
    label: "big 96k-bit add/sub",
  )
  try expect(
    condition: bigint.eq(left: bigint.bitAnd(left: big96kPlus1, right: bigint.one), right: bigint.one) ? Holds : Broken,
    label: "big 96k-bit bitAnd",
  )
  let big96kShr = match bigint.shiftRight(of: big96kPlus1, by: 96000) {
    Ok(v) => v,
    Err(_) => try Err(TestFailure(message: "shr 96000")),
  }
  try expect(condition: bigint.eq(left: big96kShr, right: bigint.one) ? Holds : Broken, label: "big 96k-bit shiftRight")

  let big1M = match bigint.shiftLeft(of: bigint.one, by: 1048576) {
    Ok(v) => v,
    Err(_) => try Err(TestFailure(message: "shl 1048576")),
  }
  let big1MPlus1 = bigint.add(left: big1M, right: bigint.one)
  try expect(
    condition: bigint.eq(left: bigint.sub(left: big1MPlus1, right: big1M), right: bigint.one) ? Holds : Broken,
    label: "big 1M-bit add/sub",
  )
  let big1MShr = match bigint.shiftRight(of: big1MPlus1, by: 1048576) {
    Ok(v) => v,
    Err(_) => try Err(TestFailure(message: "shr 1048576")),
  }
  try expect(condition: bigint.eq(left: big1MShr, right: bigint.one) ? Holds : Broken, label: "big 1M-bit shiftRight")

  // Deep million-bit mask = (1 << 1048576) - 1: shifts, signed bitAnd, small-factor mul in both orders.
  let mask1M = bigint.sub(left: big1M, right: bigint.one)
  let maskShr1 = match bigint.shiftRight(of: mask1M, by: 1) {
    Ok(v) => v,
    Err(_) => try Err(TestFailure(message: "mask1M shr 1")),
  }
  let halfMask = bigint.sub(
    left: match bigint.shiftLeft(of: bigint.one, by: 1048575) {
      Ok(v) => v,
      Err(_) => try Err(TestFailure(message: "1 << 1048575")),
    },
    right: bigint.one,
  )
  try expect(condition: bigint.eq(left: maskShr1, right: halfMask) ? Holds : Broken, label: "big mask1M >> 1")
  let topBit1M = match bigint.shiftLeft(of: bigint.one, by: 1048575) {
    Ok(v) => v,
    Err(_) => try Err(TestFailure(message: "topBit 1 << 1048575")),
  }
  let maskedTop = bigint.bitAnd(left: mask1M, right: bigint.neg(of: topBit1M))
  try expect(condition: bigint.eq(left: maskedTop, right: topBit1M) ? Holds : Broken, label: "big mask1M & -(1 << 1048575)")
  let threeBig = bigint.fromInt(of: 3)
  let mulMaskRight = bigint.mul(left: mask1M, right: threeBig)
  let mulMaskLeft = bigint.mul(left: threeBig, right: mask1M)
  try expect(condition: bigint.eq(left: mulMaskRight, right: mulMaskLeft) ? Holds : Broken, label: "big mask1M * 3 == 3 * mask1M")

  // Regression: pow exact bit-length bound & O(1) trivial bases.
  try expect(
    condition: match bigint.pow(base: bigint.fromInt(of: 2), exponent: 999999999) {
      Err(_) => Holds,
      Ok(_) => Broken,
    },
    label: "big pow(2, 999999999) bounded OutOfRange",
  )
  let halfBase3 = match bigint.shiftLeft(of: threeBig, by: 524287) {
    Ok(v) => v,
    Err(_) => try Err(TestFailure(message: "3 << 524287")),
  }
  try expect(
    condition: match bigint.pow(base: halfBase3, exponent: 2) {
      Err(_) => Holds,
      Ok(_) => Broken,
    },
    label: "big pow(3 << 524287, 2) exact bitLength OutOfRange",
  )
  let overBase3 = match bigint.shiftLeft(of: threeBig, by: 1048576) {
    Ok(v) => v,
    Err(_) => try Err(TestFailure(message: "3 << 1048576")),
  }
  try expect(
    condition: match bigint.pow(base: overBase3, exponent: 1) {
      Err(_) => Holds,
      Ok(_) => Broken,
    },
    label: "big pow(3 << 1048576, 1) exact bitLength OutOfRange",
  )
  try expect(
    condition: bigint.pow(base: bigint.zero, exponent: 999999999) == Ok(bigint.zero) ? Holds : Broken,
    label: "big pow(0, 999999999) O(1)",
  )
  try expect(
    condition: bigint.pow(base: bigint.one, exponent: 999999999) == Ok(bigint.one) ? Holds : Broken,
    label: "big pow(1, 999999999) O(1)",
  )
  let negOneBig = bigint.fromInt(of: -1)
  try expect(
    condition: bigint.pow(base: negOneBig, exponent: 999999999) == Ok(negOneBig) ? Holds : Broken,
    label: "big pow(-1, odd) O(1)",
  )
  try expect(
    condition: bigint.pow(base: negOneBig, exponent: 999999998) == Ok(bigint.one) ? Holds : Broken,
    label: "big pow(-1, even) O(1)",
  )

  log.info(message: `bigint: ok`)
  return Ok(void)
}

function mustDec(text: String): Result<Decimal, TestFailure> {
  return Ok(match decimal.fromString(of: text) {
    Ok(v) => v,
    Err(_) => try Err(TestFailure(message: `bad decimal literal: ${text}`)),
  })
}

function mustDecOk(res: Result<Decimal, DecimalError>, label: String): Result<Decimal, TestFailure> {
  return Ok(match res {
    Ok(v) => v,
    Err(_) => try Err(TestFailure(message: `decimal op failed: ${label}`)),
  })
}

function roundStr(value: String, scale: Int, mode: RoundingMode): Result<String, TestFailure> {
  let d = try mustDec(text: value)
  return Ok(decimal.toString(of: try mustDecOk(
    res: decimal.round(of: d, scale: scale, mode: mode),
    label: `round ${value}`,
  )))
}

function verifyDecimalSuite(): Result<void, TestFailure> {
  // Exact 0.1 + 0.2 == 0.3 (zero binary float drift!).
  let d01 = try mustDec(text: "0.1")
  let d02 = try mustDec(text: "0.2")
  let d03 = try mustDec(text: "0.3")
  let sum03 = try mustDecOk(res: decimal.add(left: d01, right: d02), label: "0.1+0.2")
  try expect(condition: decimal.eq(left: sum03, right: d03) ? Holds : Broken, label: "dec 0.1 + 0.2 == 0.3")
  try expect(condition: decimal.toString(of: sum03) == "0.3" ? Holds : Broken, label: "dec 0.1+0.2 str")

  // High-precision financial calculation exceeding IEEE-754 double precision!
  let finA = try mustDec(text: "10000000000000000.01")
  let finB = try mustDec(text: "0.02")
  let finSum = try mustDecOk(res: decimal.add(left: finA, right: finB), label: "fin add")
  try expect(
    condition: decimal.toString(of: finSum) == "10000000000000000.03" ? Holds : Broken,
    label: "dec high precision finance add",
  )

  // Scientific notation, trailing zeros, normalization, equality across scales.
  try expect(condition: decimal.toString(of: try mustDec(text: "1e-6")) == "0.000001" ? Holds : Broken, label: "dec 1e-6")
  try expect(condition: decimal.toString(of: try mustDec(text: "1.25E+4")) == "12500" ? Holds : Broken, label: "dec 1.25E+4")
  try expect(condition: decimal.toString(of: try mustDec(text: "-123.450")) == "-123.450" ? Holds : Broken, label: "dec -123.450")
  try expect(
    condition: decimal.toString(of: decimal.normalize(of: try mustDec(text: "-123.450"))) == "-123.45" ? Holds : Broken,
    label: "dec normalize -123.450",
  )
  try expect(
    condition: decimal.toString(of: decimal.normalize(of: try mustDec(text: "0.000"))) == "0" ? Holds : Broken,
    label: "dec normalize 0.000",
  )
  try expect(
    condition: decimal.eq(left: try mustDec(text: "1.50"), right: try mustDec(text: "1.5")) ? Holds : Broken,
    label: "dec eq across scales",
  )
  try expect(
    condition: decimal.scale(of: try mustDec(text: "1.50")) == 2 ? Holds : Broken,
    label: "dec scale 2",
  )

  // Reject invalid syntax / NaN / Infinity.
  try expect(condition: match decimal.fromString(of: "NaN") { Err(_) => Holds, Ok(_) => Broken }, label: "dec NaN")
  try expect(condition: match decimal.fromString(of: "Infinity") { Err(_) => Holds, Ok(_) => Broken }, label: "dec Inf")
  try expect(condition: match decimal.fromString(of: "") { Err(_) => Holds, Ok(_) => Broken }, label: "dec empty")
  try expect(condition: match decimal.fromString(of: "1.2.3") { Err(_) => Holds, Ok(_) => Broken }, label: "dec 1.2.3")
  try expect(condition: match decimal.fromString(of: "1e") { Err(_) => Holds, Ok(_) => Broken }, label: "dec 1e")

  // All 6 rounding modes on positive & negative half-ties: 2.5, 3.5, -2.5, -3.5!
  try expect(condition: (try roundStr(value: "2.5", scale: 0, mode: HalfEven)) == "2" ? Holds : Broken, label: "HalfEven 2.5")
  try expect(condition: (try roundStr(value: "3.5", scale: 0, mode: HalfEven)) == "4" ? Holds : Broken, label: "HalfEven 3.5")
  try expect(condition: (try roundStr(value: "-2.5", scale: 0, mode: HalfEven)) == "-2" ? Holds : Broken, label: "HalfEven -2.5")
  try expect(condition: (try roundStr(value: "-3.5", scale: 0, mode: HalfEven)) == "-4" ? Holds : Broken, label: "HalfEven -3.5")

  try expect(condition: (try roundStr(value: "2.5", scale: 0, mode: HalfUp)) == "3" ? Holds : Broken, label: "HalfUp 2.5")
  try expect(condition: (try roundStr(value: "3.5", scale: 0, mode: HalfUp)) == "4" ? Holds : Broken, label: "HalfUp 3.5")
  try expect(condition: (try roundStr(value: "-2.5", scale: 0, mode: HalfUp)) == "-3" ? Holds : Broken, label: "HalfUp -2.5")
  try expect(condition: (try roundStr(value: "-3.5", scale: 0, mode: HalfUp)) == "-4" ? Holds : Broken, label: "HalfUp -3.5")

  try expect(condition: (try roundStr(value: "2.5", scale: 0, mode: HalfDown)) == "2" ? Holds : Broken, label: "HalfDown 2.5")
  try expect(condition: (try roundStr(value: "3.5", scale: 0, mode: HalfDown)) == "3" ? Holds : Broken, label: "HalfDown 3.5")
  try expect(condition: (try roundStr(value: "-2.5", scale: 0, mode: HalfDown)) == "-2" ? Holds : Broken, label: "HalfDown -2.5")
  try expect(condition: (try roundStr(value: "-3.5", scale: 0, mode: HalfDown)) == "-3" ? Holds : Broken, label: "HalfDown -3.5")

  try expect(condition: (try roundStr(value: "2.5", scale: 0, mode: Floor)) == "2" ? Holds : Broken, label: "Floor 2.5")
  try expect(condition: (try roundStr(value: "3.5", scale: 0, mode: Floor)) == "3" ? Holds : Broken, label: "Floor 3.5")
  try expect(condition: (try roundStr(value: "-2.5", scale: 0, mode: Floor)) == "-3" ? Holds : Broken, label: "Floor -2.5")
  try expect(condition: (try roundStr(value: "-3.5", scale: 0, mode: Floor)) == "-4" ? Holds : Broken, label: "Floor -3.5")
  try expect(condition: (try roundStr(value: "-0.1", scale: 0, mode: Floor)) == "-1" ? Holds : Broken, label: "Floor -0.1")

  try expect(condition: (try roundStr(value: "2.5", scale: 0, mode: Ceiling)) == "3" ? Holds : Broken, label: "Ceiling 2.5")
  try expect(condition: (try roundStr(value: "3.5", scale: 0, mode: Ceiling)) == "4" ? Holds : Broken, label: "Ceiling 3.5")
  try expect(condition: (try roundStr(value: "-2.5", scale: 0, mode: Ceiling)) == "-2" ? Holds : Broken, label: "Ceiling -2.5")
  try expect(condition: (try roundStr(value: "-3.5", scale: 0, mode: Ceiling)) == "-3" ? Holds : Broken, label: "Ceiling -3.5")
  try expect(condition: (try roundStr(value: "0.1", scale: 0, mode: Ceiling)) == "1" ? Holds : Broken, label: "Ceiling 0.1")

  try expect(condition: (try roundStr(value: "2.5", scale: 0, mode: Truncate)) == "2" ? Holds : Broken, label: "Truncate 2.5")
  try expect(condition: (try roundStr(value: "3.5", scale: 0, mode: Truncate)) == "3" ? Holds : Broken, label: "Truncate 3.5")
  try expect(condition: (try roundStr(value: "-2.5", scale: 0, mode: Truncate)) == "-2" ? Holds : Broken, label: "Truncate -2.5")
  try expect(condition: (try roundStr(value: "-3.5", scale: 0, mode: Truncate)) == "-3" ? Holds : Broken, label: "Truncate -3.5")

  // divRounded & division by zero rejection & rescale.
  let oneThird = try mustDecOk(
    res: decimal.divRounded(
      left: decimal.one,
      right: decimal.fromInt(of: 3),
      scale: 6,
      mode: HalfEven,
    ),
    label: "dec 1/3",
  )
  try expect(condition: decimal.toString(of: oneThird) == "0.333333" ? Holds : Broken, label: "dec 1/3 scale 6")
  let twoThirds = try mustDecOk(
    res: decimal.divRounded(
      left: decimal.fromInt(of: 2),
      right: decimal.fromInt(of: 3),
      scale: 6,
      mode: HalfUp,
    ),
    label: "dec 2/3",
  )
  try expect(condition: decimal.toString(of: twoThirds) == "0.666667" ? Holds : Broken, label: "dec 2/3 scale 6")
  try expect(
    condition: match decimal.divRounded(
      left: decimal.one,
      right: decimal.zero,
      scale: 2,
      mode: HalfEven,
    ) {
      Err(DivideByZero) => Holds,
      _ => Broken,
    },
    label: "dec div by zero",
  )
  let rescaledUp = try mustDecOk(
    res: decimal.rescale(of: try mustDec(text: "42.5"), scale: 4, mode: HalfEven),
    label: "dec rescale up",
  )
  try expect(condition: decimal.toString(of: rescaledUp) == "42.5000" ? Holds : Broken, label: "dec rescale up")
  let prodDec = try mustDecOk(
    res: decimal.mul(left: try mustDec(text: "19.99"), right: try mustDec(text: "1.0825")),
    label: "dec tax mul",
  )
  let prodRounded = try mustDecOk(
    res: decimal.round(of: prodDec, scale: 2, mode: HalfEven),
    label: "dec tax round",
  )
  try expect(condition: decimal.toString(of: prodRounded) == "21.64" ? Holds : Broken, label: "dec tax mul+round")

  // Regression: extreme scientific exponents, O(1) zero/underflow paths, bounded mul/add!
  let zeroBigExp = try mustDec(text: "0e100000")
  try expect(condition: decimal.eq(left: zeroBigExp, right: decimal.zero) ? Holds : Broken, label: "dec 0e100000 == 0")
  try expect(condition: decimal.toString(of: zeroBigExp) == "0" ? Holds : Broken, label: "dec 0e100000 str")

  let hugePos = try mustDec(text: "1e100000")
  let hugePosAlt = try mustDec(text: "10e99999")
  let tinyPos = try mustDec(text: "1e-100000")
  try expect(condition: decimal.toString(of: hugePos) == "1e+100000" ? Holds : Broken, label: "dec 1e100000 str")
  try expect(condition: decimal.toString(of: tinyPos) == "1e-100000" ? Holds : Broken, label: "dec 1e-100000 str")
  try expect(condition: decimal.eq(left: hugePos, right: hugePosAlt) ? Holds : Broken, label: "dec 1e100000 == 10e99999")
  try expect(
    condition: match decimal.compare(left: hugePos, right: tinyPos) { Greater => Holds, _ => Broken },
    label: "dec 1e100000 > 1e-100000 O(1)",
  )
  try expect(
    condition: decimal.toString(of: decimal.normalize(of: hugePos)) == "1e+100000" ? Holds : Broken,
    label: "dec normalize 1e100000 O(1)",
  )
  try expect(
    condition: match decimal.mul(left: tinyPos, right: tinyPos) {
      Err(ScaleOutOfRange) => Holds,
      _ => Broken,
    },
    label: "dec mul scale overflow Err(ScaleOutOfRange)",
  )
  try expect(
    condition: match decimal.add(left: hugePos, right: decimal.one) {
      Err(ScaleOutOfRange) => Holds,
      _ => Broken,
    },
    label: "dec add extreme scale gap Err(ScaleOutOfRange)",
  )
  let zeroDivTiny = try mustDecOk(
    res: decimal.divRounded(
      left: try mustDec(text: "0e-100000"),
      right: decimal.fromInt(of: 10),
      scale: 2,
      mode: HalfEven,
    ),
    label: "dec 0e-100000 / 10",
  )
  try expect(condition: decimal.toString(of: zeroDivTiny) == "0.00" ? Holds : Broken, label: "dec 0e-100000 / 10 == 0.00")

  let tinyDivEven = try mustDecOk(
    res: decimal.divRounded(
      left: tinyPos,
      right: decimal.fromInt(of: 10),
      scale: 0,
      mode: HalfEven,
    ),
    label: "dec tiny / 10 HalfEven",
  )
  let tinyDivCeil = try mustDecOk(
    res: decimal.divRounded(
      left: tinyPos,
      right: decimal.fromInt(of: 10),
      scale: 0,
      mode: Ceiling,
    ),
    label: "dec tiny / 10 Ceiling",
  )
  let negTinyDivFloor = try mustDecOk(
    res: decimal.divRounded(
      left: decimal.neg(of: tinyPos),
      right: decimal.fromInt(of: 10),
      scale: 0,
      mode: Floor,
    ),
    label: "dec -tiny / 10 Floor",
  )
  let tinyRoundCeil = try mustDecOk(
    res: decimal.round(of: tinyPos, scale: 0, mode: Ceiling),
    label: "dec round tiny Ceiling",
  )
  try expect(condition: decimal.toString(of: tinyDivEven) == "0" ? Holds : Broken, label: "dec 1e-100000 / 10 HalfEven == 0")
  try expect(condition: decimal.toString(of: tinyDivCeil) == "1" ? Holds : Broken, label: "dec 1e-100000 / 10 Ceiling == 1")
  try expect(condition: decimal.toString(of: negTinyDivFloor) == "-1" ? Holds : Broken, label: "dec -1e-100000 / 10 Floor == -1")
  try expect(condition: decimal.toString(of: tinyRoundCeil) == "1" ? Holds : Broken, label: "dec round 1e-100000 Ceiling == 1")

  // Boundary regression: round(rescale(0.01, 4002), 0, mode) matches divRounded!
  let rescaled4002 = try mustDecOk(
    res: decimal.rescale(of: try mustDec(text: "0.01"), scale: 4002, mode: HalfEven),
    label: "dec rescale 0.01 -> 4002",
  )
  let round4002Even = try mustDecOk(
    res: decimal.round(of: rescaled4002, scale: 0, mode: HalfEven),
    label: "dec round 4002 HalfEven",
  )
  let div4002Even = try mustDecOk(
    res: decimal.divRounded(
      left: rescaled4002,
      right: decimal.one,
      scale: 0,
      mode: HalfEven,
    ),
    label: "dec divRounded 4002 HalfEven",
  )
  let round4002Ceil = try mustDecOk(
    res: decimal.round(of: rescaled4002, scale: 0, mode: Ceiling),
    label: "dec round 4002 Ceiling",
  )
  let div4002Ceil = try mustDecOk(
    res: decimal.divRounded(
      left: rescaled4002,
      right: decimal.one,
      scale: 0,
      mode: Ceiling,
    ),
    label: "dec divRounded 4002 Ceiling",
  )
  try expect(
    condition: decimal.toString(of: round4002Even) == "0"
      && decimal.eq(left: round4002Even, right: div4002Even) ? Holds : Broken,
    label: "dec round 4002 HalfEven matches divRounded",
  )
  try expect(
    condition: decimal.toString(of: round4002Ceil) == "1"
      && decimal.eq(left: round4002Ceil, right: div4002Ceil) ? Holds : Broken,
    label: "dec round 4002 Ceiling matches divRounded",
  )

  log.info(message: `decimal: ok fin=${decimal.toString(of: finSum)} tax=${decimal.toString(of: prodRounded)}`)
  return Ok(void)
}

function checks(): Result<Int, TestFailure> {
  try verifyVectorSuite()
  try verifyByteBuilderSuite()
  try verifyU64I64Suite()
  try verifyBigIntSuite()
  try verifyDecimalSuite()
  log.info(message: "ALL_TRACK_P5_PASSED")
  return Ok(0)
}

export function main(): Int {
  return match checks() {
    Ok(code) => code,
    Err(failure) => {
      log.error(message: failure.message)
      produce 1
    },
  }
}

test "vector persistent trie operations" {
  return verifyVectorSuite()
}

test "byte_builder linear binary assembly" {
  return verifyByteBuilderSuite()
}

test "u64 and i64 full 64-bit arithmetic and bitwise" {
  return verifyU64I64Suite()
}

test "bigint arbitrary-precision 256-bit and 1024-bit operations" {
  return verifyBigIntSuite()
}

test "decimal exact financial arithmetic and all 6 rounding modes" {
  return verifyDecimalSuite()
}
