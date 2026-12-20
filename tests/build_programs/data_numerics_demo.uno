// Comprehensive verification suite for Track P5 core data structures & numerics:
// uno:vector, uno:byte_builder, uno:u64, uno:i64, uno:bigint, uno:decimal.

import { Keep, Drop } from "uno:core"
import "uno:log" as log
import "uno:bytes" as bytes
import "uno:vector" as vector
import { type Vector, Popped, Empty, NonEmpty } from "uno:vector"
import "uno:byte_builder" as byteBuilder
import {
  type =ByteBuilder,
  type =ByteBuilderStep,
  Appended,
  BuilderFailed,
  MeasuredByteBuilder,
  InvalidCapacity,
  LimitExceeded,
  ValueOutOfRange,
} from "uno:byte_builder"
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
  type RoundingMode,
  HalfEven,
  HalfUp,
  HalfDown,
  Floor,
  Ceiling,
  Truncate,
  DivideByZero,
} from "uno:decimal"

function expect(condition: Bool, label: String): void {
  if (!condition) {
    return panic(`FAILED: ${label}`)
  }
  return void
}

function add1(n: Int): Int {
  return match n + 1 {
    Ok(v) => v,
    Err(_) => panic("demo add1 overflow"),
  }
}

function sub1(n: Int): Int {
  return match n - 1 {
    Ok(v) => v,
    Err(_) => panic("demo sub1 overflow"),
  }
}

function exactAdd(a: Int, b: Int): Int {
  return match a + b {
    Ok(v) => v,
    Err(_) => panic("demo exactAdd overflow"),
  }
}

function exactMul(a: Int, b: Int): Int {
  return match a * b {
    Ok(v) => v,
    Err(_) => panic("demo exactMul overflow"),
  }
}

function exactRem(a: Int, b: Int): Int {
  return match a % b {
    Ok(v) => v,
    Err(_) => panic("demo exactRem overflow"),
  }
}

// ============================================================================
// 1. Vector<T> verification (0..2000 elements, immutability, structural sharing)
// ============================================================================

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

function popN(vec: Vector<Int>, remaining: Int): Vector<Int> {
  if (remaining <= 0) {
    return vec
  }
  return match vector.pop(of: vec) {
    None => panic("popN unexpected empty"),
    Some(Popped(_, rest)) => popN(vec: rest, remaining: sub1(n: remaining)),
  }
}

function verifyVectorSuite(): void {
  let emptyVec: Vector<Int> = vector.empty()
  expect(condition: vector.length(of: emptyVec) == 0, label: "vec empty len")
  expect(
    condition: match vector.isEmpty(of: emptyVec) { Empty => true, NonEmpty => false },
    label: "vec empty isEmpty",
  )
  expect(condition: !vector.toBool(of: emptyVec), label: "vec empty toBool")
  expect(
    condition: match vector.get(of: emptyVec, at: 0) { None => true, Some(_) => false },
    label: "vec empty get 0",
  )
  expect(
    condition: match vector.pop(of: emptyVec) { None => true, Some(_) => false },
    label: "vec empty pop",
  )
  expect(
    condition: match vector.set(in: emptyVec, at: 0, value: 9) { Err(_) => true, Ok(_) => false },
    label: "vec empty set err",
  )

  // Build 2000 elements crossing 16, 256, 4096 trie levels.
  let v2000 = pushRange(vec: emptyVec, current: 0, end: 2000)
  expect(condition: vector.length(of: v2000) == 2000, label: "vec 2000 len")
  expect(
    condition: match vector.isEmpty(of: v2000) { NonEmpty => true, Empty => false },
    label: "vec 2000 nonEmpty",
  )
  expect(condition: vector.toBool(of: v2000), label: "vec 2000 toBool")

  // Spot check boundaries and out-of-bounds indices.
  expect(condition: vector.get(of: v2000, at: 0) == Some(0), label: "vec get 0")
  expect(condition: vector.get(of: v2000, at: 15) == Some(15), label: "vec get 15")
  expect(condition: vector.get(of: v2000, at: 16) == Some(16), label: "vec get 16")
  expect(condition: vector.get(of: v2000, at: 255) == Some(255), label: "vec get 255")
  expect(condition: vector.get(of: v2000, at: 256) == Some(256), label: "vec get 256")
  expect(condition: vector.get(of: v2000, at: 1024) == Some(1024), label: "vec get 1024")
  expect(condition: vector.get(of: v2000, at: 1999) == Some(1999), label: "vec get 1999")
  expect(condition: vector.get(of: v2000, at: -1) == None, label: "vec get -1")
  expect(condition: vector.get(of: v2000, at: 2000) == None, label: "vec get 2000")

  // Verify sum via fold: 0 + 1 + ... + 1999 = 1999000.
  let sum2000 = vector.fold(
    over: v2000,
    from: 0,
    with: (acc, item) => exactAdd(a: acc, b: item),
  )
  expect(condition: sum2000 == 1999000, label: "vec fold sum 2000")

  // Structural sharing & immutability on set.
  let vUpdated = match vector.set(in: v2000, at: 777, value: 99999) {
    Ok(updated) => updated,
    Err(_) => panic("vec set 777 failed"),
  }
  expect(condition: vector.get(of: v2000, at: 777) == Some(777), label: "vec original unchanged")
  expect(condition: vector.get(of: vUpdated, at: 777) == Some(99999), label: "vec updated changed")
  expect(condition: vector.get(of: vUpdated, at: 776) == Some(776), label: "vec neighbor intact")
  expect(
    condition: match vector.set(in: v2000, at: -5, value: 1) { Err(_) => true, Ok(_) => false },
    label: "vec set negative err",
  )
  expect(
    condition: match vector.set(in: v2000, at: 2000, value: 1) { Err(_) => true, Ok(_) => false },
    label: "vec set oob err",
  )

  // Pop across radix boundaries (2000 -> 256 -> 16 -> 15 -> 0) and canonical equality.
  let poppedTo20 = popN(vec: v2000, remaining: 1980)
  let fresh20 = vector.fromList(items: [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19])
  expect(condition: vector.length(of: poppedTo20) == 20, label: "vec pop len 20")
  expect(condition: poppedTo20 == fresh20, label: "vec canonical shape after pop 20")
  let poppedTo15 = popN(vec: poppedTo20, remaining: 5)
  let fresh15 = pushRange(vec: emptyVec, current: 0, end: 15)
  expect(condition: poppedTo15 == fresh15, label: "vec canonical shape after pop 15")
  let poppedTo0 = popN(vec: poppedTo15, remaining: 15)
  expect(condition: poppedTo0 == emptyVec, label: "vec pop all to empty")

  // Slice crossing multiple subtrees, concat, toList/fromList roundtrip.
  let sliced = vector.slice(of: v2000, from: 250, to: 270)
  expect(condition: vector.length(of: sliced) == 20, label: "vec slice len")
  expect(
    condition: vector.toList(of: sliced) == [250, 251, 252, 253, 254, 255, 256, 257, 258, 259, 260, 261, 262, 263, 264, 265, 266, 267, 268, 269],
    label: "vec slice exact order",
  )
  expect(
    condition: vector.length(of: vector.slice(of: v2000, from: 500, to: 400)) == 0,
    label: "vec empty inverted slice",
  )
  let clamped = vector.slice(of: fresh15, from: -10, to: 100)
  expect(condition: clamped == fresh15, label: "vec clamped full slice")

  let joined = vector.concat(
    left: vector.fromList(items: [1, 2, 3]),
    right: vector.fromList(items: [4, 5, 6, 7]),
  )
  expect(
    condition: vector.toList(of: joined) == [1, 2, 3, 4, 5, 6, 7],
    label: "vec concat",
  )

  // map, filter (Keep/Drop), findIndex.
  let doubled = vector.map(over: joined, transform: (x) => exactMul(a: x, b: 2))
  expect(
    condition: vector.toList(of: doubled) == [2, 4, 6, 8, 10, 12, 14],
    label: "vec map",
  )
  let evens = vector.filter(
    over: joined,
    where: (x) => exactRem(a: x, b: 2) == 0 ? Keep : Drop,
  )
  expect(condition: vector.toList(of: evens) == [2, 4, 6], label: "vec filter")
  let foundIdx = vector.findIndex(
    in: v2000,
    where: (x) => x == 1337 ? Keep : Drop,
  )
  expect(condition: foundIdx == Some(1337), label: "vec findIndex found")
  let missingIdx = vector.findIndex(
    in: v2000,
    where: (x) => x == 9999 ? Keep : Drop,
  )
  expect(condition: missingIdx == None, label: "vec findIndex missing")

  log.info(message: `vector: ok len=${vector.length(of: v2000)} sum=${sum2000}`)
  return void
}

// ============================================================================
// 2. ByteBuilder verification (linear ownership, endianness, bounds, roundtrip)
// ============================================================================

function unwrapStep(step: =ByteBuilderStep, label: String): =ByteBuilder {
  return match step {
    Appended(=b) => b,
    BuilderFailed(=b, _) => {
      byteBuilder.discard(builder: b)
      produce panic(`ByteBuilder unexpected failure: ${label}`)
    },
  }
}

function appendRepeatedU8(
  builder: =ByteBuilder,
  current: Int,
  end: Int,
): =ByteBuilder {
  if (current >= end) {
    return builder
  }
  let =next = unwrapStep(
    step: byteBuilder.appendU8(builder: builder, value: exactRem(a: current, b: 256)),
    label: "appendRepeatedU8",
  )
  return appendRepeatedU8(builder: next, current: add1(n: current), end: end)
}

function verifyByteBuilderSuite(): void {
  // Invalid capacity rejections.
  expect(
    condition: match byteBuilder.create(maximumBytes: -1) {
      Err(InvalidCapacity) => true,
      Ok(=b) => {
        byteBuilder.discard(builder: b)
        produce false
      },
      Err(_) => false,
    },
    label: "bb negative cap",
  )
  expect(
    condition: match byteBuilder.create(maximumBytes: 67108865) {
      Err(InvalidCapacity) => true,
      Ok(=b) => {
        byteBuilder.discard(builder: b)
        produce false
      },
      Err(_) => false,
    },
    label: "bb over 64MiB cap",
  )

  // Write all integer endian formats + UTF-8 + raw bytes.
  let u64Val = match u64.fromHex(of: "0123456789abcdef") {
    Ok(v) => v,
    Err(_) => panic("bb u64 hex"),
  }
  let i64Val = match i64.fromString(of: "-1234567890123456789") {
    Ok(v) => v,
    Err(_) => panic("bb i64 dec"),
  }

  let =b0 = match byteBuilder.create(maximumBytes: 1024) {
    Ok(=b) => b,
    Err(_) => panic("bb create 1024"),
  }
  let =b1 = unwrapStep(step: byteBuilder.appendU8(builder: b0, value: 171), label: "u8")
  let =b2 = unwrapStep(step: byteBuilder.appendU16Be(builder: b1, value: 4660), label: "u16be")
  let =b3 = unwrapStep(step: byteBuilder.appendU16Le(builder: b2, value: 4660), label: "u16le")
  let =b4 = unwrapStep(step: byteBuilder.appendU32Be(builder: b3, value: 305419896), label: "u32be")
  let =b5 = unwrapStep(step: byteBuilder.appendU32Le(builder: b4, value: 305419896), label: "u32le")
  let =b6 = unwrapStep(step: byteBuilder.appendI32Be(builder: b5, value: -1), label: "i32be")
  let =b7 = unwrapStep(step: byteBuilder.appendI32Le(builder: b6, value: -2), label: "i32le")
  let =b8 = unwrapStep(step: byteBuilder.appendU64Be(builder: b7, value: u64Val), label: "u64be")
  let =b9 = unwrapStep(step: byteBuilder.appendU64Le(builder: b8, value: u64Val), label: "u64le")
  let =b10 = unwrapStep(step: byteBuilder.appendI64Be(builder: b9, value: i64Val), label: "i64be")
  let =b11 = unwrapStep(step: byteBuilder.appendI64Le(builder: b10, value: i64Val), label: "i64le")
  let =b12 = unwrapStep(step: byteBuilder.appendUtf8(builder: b11, text: "uno!"), label: "utf8")
  let MeasuredByteBuilder(=b13, measuredLen) = byteBuilder.measure(builder: b12)
  // Expected: 1 + 2 + 2 + 4 + 4 + 4 + 4 + 8 + 8 + 8 + 8 + 4 = 57 bytes.
  expect(condition: measuredLen == 57, label: "bb measure 57")

  // Out-of-range scalar rejected without losing builder state.
  let =b14 = match byteBuilder.appendU8(builder: b13, value: 256) {
    BuilderFailed(=b, ValueOutOfRange) => b,
    Appended(=b) => {
      byteBuilder.discard(builder: b)
      produce panic("bb should reject u8=256")
    },
    BuilderFailed(=b, _) => {
      byteBuilder.discard(builder: b)
      produce panic("bb wrong error for u8=256")
    },
  }
  let out = byteBuilder.finish(builder: b14)
  expect(condition: bytes.length(of: out) == 57, label: "bb finish len 57")
  expect(condition: bytes.readU8(of: out, at: 0) == Ok(171), label: "bb byte 0")
  expect(condition: bytes.readI32Be(of: out, at: 13) == Ok(-1), label: "bb i32be -1")

  // Round-trip U64 BE/LE and I64 BE/LE from assembled buffer!
  let rtU64Be = u64.fromBytesBe(of: bytes.slice(of: out, from: 21, to: 29))
  let rtU64Le = u64.fromBytesLe(of: bytes.slice(of: out, from: 29, to: 37))
  let rtI64Be = i64.fromBytesBe(of: bytes.slice(of: out, from: 37, to: 45))
  let rtI64Le = i64.fromBytesLe(of: bytes.slice(of: out, from: 45, to: 53))
  expect(condition: rtU64Be == Ok(u64Val), label: "bb roundtrip u64Be")
  expect(condition: rtU64Le == Ok(u64Val), label: "bb roundtrip u64Le")
  expect(condition: rtI64Be == Ok(i64Val), label: "bb roundtrip i64Be")
  expect(condition: rtI64Le == Ok(i64Val), label: "bb roundtrip i64Le")
  expect(
    condition: bytes.toUtf8(of: bytes.slice(of: out, from: 53, to: 57)) == Some("uno!"),
    label: "bb roundtrip utf8",
  )

  // LimitExceeded check + discard check.
  let =lim0 = match byteBuilder.create(maximumBytes: 4) {
    Ok(=b) => b,
    Err(_) => panic("bb create 4"),
  }
  let =lim1 = unwrapStep(step: byteBuilder.appendUtf8(builder: lim0, text: "abc"), label: "lim abc")
  let =lim2 = match byteBuilder.appendUtf8(builder: lim1, text: "de") {
    BuilderFailed(=b, LimitExceeded) => b,
    Appended(=b) => {
      byteBuilder.discard(builder: b)
      produce panic("bb expected LimitExceeded")
    },
    BuilderFailed(=b, _) => {
      byteBuilder.discard(builder: b)
      produce panic("bb expected LimitExceeded error")
    },
  }
  let limOut = byteBuilder.finish(builder: lim2)
  expect(condition: bytes.toUtf8(of: limOut) == Some("abc"), label: "bb state intact after LimitExceeded")

  // Flush threshold stress: 600 single-byte appends (crosses 256-byte pending flush twice).
  let =big0 = match byteBuilder.create(maximumBytes: 1000) {
    Ok(=b) => b,
    Err(_) => panic("bb create 1000"),
  }
  let =big1 = appendRepeatedU8(builder: big0, current: 0, end: 600)
  let bigOut = byteBuilder.finish(builder: big1)
  expect(condition: bytes.length(of: bigOut) == 600, label: "bb 600 bytes len")
  expect(condition: bytes.readU8(of: bigOut, at: 0) == Ok(0), label: "bb 600 byte 0")
  expect(condition: bytes.readU8(of: bigOut, at: 255) == Ok(255), label: "bb 600 byte 255")
  expect(condition: bytes.readU8(of: bigOut, at: 599) == Ok(87), label: "bb 600 byte 599")

  // Explicit discard path.
  let =disc0 = match byteBuilder.create(maximumBytes: 16) {
    Ok(=b) => b,
    Err(_) => panic("bb create discard"),
  }
  let =disc1 = unwrapStep(step: byteBuilder.appendU32Be(builder: disc0, value: 42), label: "disc u32")
  byteBuilder.discard(builder: disc1)

  log.info(message: `byte_builder: ok out=${bytes.length(of: out)} big=${bytes.length(of: bigOut)}`)
  return void
}

// ============================================================================
// 3. U64 & I64 verification (boundary values, overflow traps, bitwise, oracle)
// ============================================================================

function mustU64(text: String): U64 {
  return match u64.fromString(of: text) {
    Ok(v) => v,
    Err(_) => panic(`bad u64 literal: ${text}`),
  }
}

function mustI64(text: String): I64 {
  return match i64.fromString(of: text) {
    Ok(v) => v,
    Err(_) => panic(`bad i64 literal: ${text}`),
  }
}

function verifyU64I64Suite(): void {
  // Boundary strings and exact roundtrips.
  expect(condition: u64.toString(of: u64.zero) == "0", label: "u64 0")
  expect(condition: u64.toString(of: u64.one) == "1", label: "u64 1")
  expect(
    condition: u64.toString(of: u64.maxValue) == "18446744073709551615",
    label: "u64 max dec",
  )
  expect(
    condition: u64.toHex(of: u64.maxValue) == "ffffffffffffffff",
    label: "u64 max hex",
  )
  expect(
    condition: u64.fromString(of: "18446744073709551615") == Ok(u64.maxValue),
    label: "u64 parse max",
  )
  expect(
    condition: match u64.fromString(of: "18446744073709551616") { Err(_) => true, Ok(_) => false },
    label: "u64 parse max+1 err",
  )
  expect(
    condition: u64.fromHex(of: "0xdeadbeefcafebabe") == u64.fromHex(of: "DEADBEEFCAFEBABE"),
    label: "u64 hex prefix case",
  )

  // 2^32 - 1, 2^32, 2^53 - 1, 2^53 boundaries.
  let two32m1 = mustU64(text: "4294967295")
  let two32 = mustU64(text: "4294967296")
  let maxSafe = mustU64(text: "9007199254740991")
  let overSafe = mustU64(text: "9007199254740992")
  expect(condition: u64.add(left: two32m1, right: u64.one) == Ok(two32), label: "u64 2^32-1 + 1")
  expect(condition: u64.toInt(of: maxSafe) == Ok(9007199254740991), label: "u64 maxSafe toInt")
  expect(
    condition: match u64.toInt(of: overSafe) { Err(_) => true, Ok(_) => false },
    label: "u64 overSafe toInt err",
  )
  expect(
    condition: match u64.fromInt(of: -1) { Err(_) => true, Ok(_) => false },
    label: "u64 fromInt -1 err",
  )

  // Wrapping & checked U64 arithmetic.
  expect(
    condition: u64.wrappingAdd(left: u64.maxValue, right: u64.one) == u64.zero,
    label: "u64 wrap add",
  )
  expect(
    condition: u64.wrappingSub(left: u64.zero, right: u64.one) == u64.maxValue,
    label: "u64 wrap sub",
  )
  expect(
    condition: match u64.add(left: u64.maxValue, right: u64.one) { Err(Overflow) => true, _ => false },
    label: "u64 checked add overflow",
  )
  expect(
    condition: match u64.sub(left: u64.zero, right: u64.one) { Err(Overflow) => true, _ => false },
    label: "u64 checked sub overflow",
  )
  expect(
    condition: match u64.div(left: u64.one, right: u64.zero) { Err(DivisionByZero) => true, _ => false },
    label: "u64 div zero",
  )

  let uA = mustU64(text: "12345678901234567890")
  let uB = mustU64(text: "9876543210987")
  let uMulWrap = u64.wrappingMul(left: uA, right: uB)
  let uDiv = match u64.div(left: uA, right: uB) { Ok(v) => v, Err(_) => panic("u64 div") }
  let uRem = match u64.rem(left: uA, right: uB) { Ok(v) => v, Err(_) => panic("u64 rem") }
  expect(
    condition: u64.add(
      left: match u64.mul(left: uDiv, right: uB) { Ok(v) => v, Err(_) => panic("u64 mul check") },
      right: uRem,
    ) == Ok(uA),
    label: "u64 div/rem identity",
  )
  expect(
    condition: match u64.mul(left: uA, right: uB) { Err(Overflow) => true, _ => false },
    label: "u64 checked mul overflow",
  )

  // Bitwise, shifts, rotates, clz/ctz/popCount.
  let pat = match u64.fromHex(of: "f00000000000000f") { Ok(v) => v, Err(_) => panic("pat") }
  let shl4 = match u64.shiftLeft(of: pat, by: 4) { Ok(v) => v, Err(_) => panic("shl4") }
  let shr4 = match u64.logicalShiftRight(of: pat, by: 4) { Ok(v) => v, Err(_) => panic("shr4") }
  let rotl4 = match u64.rotateLeft(of: pat, by: 4) { Ok(v) => v, Err(_) => panic("rotl4") }
  let rotr4 = match u64.rotateRight(of: pat, by: 4) { Ok(v) => v, Err(_) => panic("rotr4") }
  expect(condition: u64.toHex(of: shl4) == "f0", label: "u64 shl 4")
  expect(condition: u64.toHex(of: shr4) == "f00000000000000", label: "u64 shr 4")
  expect(condition: u64.toHex(of: rotl4) == "ff", label: "u64 rotl 4")
  expect(condition: u64.toHex(of: rotr4) == "ff00000000000000", label: "u64 rotr 4")
  expect(condition: u64.leadingZeros(of: u64.zero) == 64, label: "u64 clz 0")
  expect(condition: u64.trailingZeros(of: u64.zero) == 64, label: "u64 ctz 0")
  expect(condition: u64.leadingZeros(of: two32) == 31, label: "u64 clz 2^32")
  expect(condition: u64.trailingZeros(of: two32) == 32, label: "u64 ctz 2^32")
  expect(condition: u64.popCount(of: pat) == 8, label: "u64 popCount pat")
  expect(condition: u64.popCount(of: u64.maxValue) == 64, label: "u64 popCount max")
  expect(
    condition: match u64.shiftLeft(of: u64.one, by: 64) { Err(_) => true, Ok(_) => false },
    label: "u64 shl 64 err",
  )
  expect(
    condition: match u64.shiftLeft(of: u64.one, by: -1) { Err(_) => true, Ok(_) => false },
    label: "u64 shl -1 err",
  )

  // I64 boundaries & signed overflow traps (MIN / -1, MIN % -1, -MIN).
  expect(
    condition: i64.toString(of: i64.minValue) == "-9223372036854775808",
    label: "i64 min str",
  )
  expect(
    condition: i64.toString(of: i64.maxValue) == "9223372036854775807",
    label: "i64 max str",
  )
  expect(
    condition: i64.fromString(of: "-9223372036854775808") == Ok(i64.minValue),
    label: "i64 parse min",
  )
  expect(
    condition: i64.fromString(of: "9223372036854775807") == Ok(i64.maxValue),
    label: "i64 parse max",
  )
  expect(
    condition: match i64.fromString(of: "9223372036854775808") { Err(_) => true, Ok(_) => false },
    label: "i64 parse max+1 err",
  )
  expect(
    condition: match i64.fromString(of: "-9223372036854775809") { Err(_) => true, Ok(_) => false },
    label: "i64 parse min-1 err",
  )

  let negOne = i64.fromInt(of: -1)
  expect(
    condition: match i64.div(left: i64.minValue, right: negOne) { Err(Overflow) => true, _ => false },
    label: "i64 MIN / -1 overflow",
  )
  expect(
    condition: match i64.rem(left: i64.minValue, right: negOne) { Err(Overflow) => true, _ => false },
    label: "i64 MIN % -1 overflow",
  )
  expect(
    condition: match i64.neg(of: i64.minValue) { Err(Overflow) => true, _ => false },
    label: "i64 -MIN overflow",
  )
  expect(
    condition: match i64.add(left: i64.maxValue, right: i64.one) { Err(Overflow) => true, _ => false },
    label: "i64 MAX + 1 overflow",
  )
  expect(
    condition: match i64.sub(left: i64.minValue, right: i64.one) { Err(Overflow) => true, _ => false },
    label: "i64 MIN - 1 overflow",
  )
  expect(
    condition: i64.lt(left: i64.minValue, right: i64.zero) && i64.gt(left: i64.maxValue, right: i64.zero),
    label: "i64 signed ordering",
  )

  // Arithmetic shift right on negative values.
  let asrMin1 = match i64.arithmeticShiftRight(of: i64.minValue, by: 1) {
    Ok(v) => v,
    Err(_) => panic("asr min 1"),
  }
  let asrMin63 = match i64.arithmeticShiftRight(of: i64.minValue, by: 63) {
    Ok(v) => v,
    Err(_) => panic("asr min 63"),
  }
  expect(
    condition: i64.toString(of: asrMin1) == "-4611686018427387904",
    label: "i64 asr MIN >> 1",
  )
  expect(condition: i64.eq(left: asrMin63, right: negOne), label: "i64 asr MIN >> 63 == -1")

  // Safe Int boundary for I64.
  let minSafeI64 = i64.fromInt(of: -9007199254740991)
  let belowSafeI64 = mustI64(text: "-9007199254740992")
  expect(condition: i64.toInt(of: minSafeI64) == Ok(-9007199254740991), label: "i64 minSafe toInt")
  expect(
    condition: match i64.toInt(of: belowSafeI64) { Err(_) => true, Ok(_) => false },
    label: "i64 belowSafe toInt err",
  )

  // Signed div/rem with negative operands.
  let iDiv = match i64.div(left: mustI64(text: "-1000000000000000007"), right: mustI64(text: "1234567")) {
    Ok(v) => v,
    Err(_) => panic("i64 div"),
  }
  let iRem = match i64.rem(left: mustI64(text: "-1000000000000000007"), right: mustI64(text: "1234567")) {
    Ok(v) => v,
    Err(_) => panic("i64 rem"),
  }

  // Emit oracle check lines for Node.js BigInt cross-verification!
  log.info(message: `ORACLE_U64_WRAP_MUL=${u64.toString(of: uMulWrap)}`)
  log.info(message: `ORACLE_U64_DIV=${u64.toString(of: uDiv)}`)
  log.info(message: `ORACLE_U64_REM=${u64.toString(of: uRem)}`)
  log.info(message: `ORACLE_I64_DIV=${i64.toString(of: iDiv)}`)
  log.info(message: `ORACLE_I64_REM=${i64.toString(of: iRem)}`)
  log.info(message: `u64_i64: ok`)
  return void
}

// ============================================================================
// 4. BigInt verification (256-bit & 1024-bit arithmetic, bitwise, Knuth div)
// ============================================================================

function mustBig(text: String): BigInt {
  return match bigint.fromString(of: text) {
    Ok(v) => v,
    Err(_) => panic(`bad bigint literal: ${text}`),
  }
}

function mustBigHex(text: String): BigInt {
  return match bigint.fromHex(of: text) {
    Ok(v) => v,
    Err(_) => panic(`bad bigint hex literal: ${text}`),
  }
}

function verifyBigIntSuite(): void {
  // Conversions and sign/zero/negative ADTs.
  expect(
    condition: match bigint.isZero(of: bigint.zero) { ZeroValue => true, NonZeroValue => false },
    label: "big 0 isZero",
  )
  expect(
    condition: match bigint.sign(of: bigint.zero) { Zero => true, _ => false },
    label: "big 0 sign",
  )
  expect(
    condition: match bigint.sign(of: bigint.fromInt(of: -5)) { Negative => true, _ => false },
    label: "big -5 sign",
  )
  expect(
    condition: match bigint.isNegative(of: bigint.fromInt(of: -5)) { NegativeValue => true, NonNegativeValue => false },
    label: "big -5 isNeg",
  )
  expect(
    condition: match bigint.isNegative(of: bigint.zero) { NonNegativeValue => true, NegativeValue => false },
    label: "big 0 nonNeg",
  )
  expect(
    condition: bigint.toString(of: bigint.fromU64(of: u64.maxValue)) == "18446744073709551615",
    label: "big fromU64 max",
  )
  expect(
    condition: bigint.toString(of: bigint.fromI64(of: i64.minValue)) == "-9223372036854775808",
    label: "big fromI64 min",
  )
  expect(
    condition: bigint.toInt(of: bigint.fromInt(of: -9007199254740991)) == Ok(-9007199254740991),
    label: "big toInt minSafe",
  )
  expect(
    condition: match bigint.toInt(of: mustBig(text: "9007199254740992")) { Err(_) => true, Ok(_) => false },
    label: "big toInt overflow",
  )

  // 256-bit operands.
  let a256 = mustBigHex(text: "0xdeadbeefcafebabe0123456789abcdef112233445566778899aabbccddeeff01")
  let b256 = mustBigHex(text: "-0x7fedcba987654321fedcba987654321000112233445566778899aabbccddeeff")
  expect(
    condition: bigint.toHex(of: a256) == "deadbeefcafebabe0123456789abcdef112233445566778899aabbccddeeff01",
    label: "big 256 hex roundtrip",
  )
  expect(
    condition: bigint.fromString(of: bigint.toString(of: a256)) == Ok(a256),
    label: "big 256 dec roundtrip",
  )

  let sum256 = bigint.add(left: a256, right: b256)
  let diff256 = bigint.sub(left: a256, right: b256)
  let prod256 = bigint.mul(left: a256, right: b256)
  let and256 = bigint.bitAnd(left: a256, right: b256)
  let or256 = bigint.bitOr(left: a256, right: b256)
  let xor256 = bigint.bitXor(left: a256, right: b256)
  let negAnd = bigint.bitAnd(left: bigint.neg(of: a256), right: b256)
  let negShr = match bigint.shiftRight(of: b256, by: 37) { Ok(v) => v, Err(_) => panic("big shr") }
  let shl73 = match bigint.shiftLeft(of: a256, by: 73) { Ok(v) => v, Err(_) => panic("big shl") }

  // 1024-bit power, division, and GCD!
  let p1024 = match bigint.pow(base: bigint.fromInt(of: 2), exponent: 1024) {
    Ok(v) => v,
    Err(_) => panic("pow 2^1024"),
  }
  let bigDividend = bigint.sub(left: p1024, right: bigint.fromInt(of: 12345))
  let bigDivisor = bigint.add(
    left: match bigint.pow(base: bigint.fromInt(of: 3), exponent: 300) { Ok(v) => v, Err(_) => panic("3^300") },
    right: bigint.fromInt(of: 777),
  )
  let DivRem(bigQ, bigR) = match bigint.divRem(left: bigDividend, right: bigDivisor) {
    Ok(pair) => pair,
    Err(_) => panic("big 1024 divRem"),
  }
  expect(
    condition: bigint.eq(
      left: bigint.add(left: bigint.mul(left: bigQ, right: bigDivisor), right: bigR),
      right: bigDividend,
    ),
    label: "big 1024 divRem identity",
  )
  expect(
    condition: bigint.ge(left: bigR, right: bigint.zero) && bigint.lt(left: bigR, right: bigDivisor),
    label: "big 1024 rem bounds",
  )

  // Negative dividend & Knuth qHat edge cases.
  let negDiv = match bigint.divRem(left: bigint.neg(of: bigDividend), right: bigDivisor) {
    Ok(pair) => pair,
    Err(_) => panic("big neg divRem"),
  }
  expect(
    condition: bigint.eq(left: negDiv.quotient, right: bigint.neg(of: bigQ))
      && bigint.eq(left: negDiv.remainder, right: bigint.neg(of: bigR)),
    label: "big truncating neg divRem",
  )
  expect(
    condition: match bigint.div(left: a256, right: bigint.zero) { Err(DivisionByZero) => true, _ => false },
    label: "big div by zero",
  )

  // Knuth qHat correction stress test: divisor with top limb 2^23 and bottom limb 2^24-1.
  let knuthA = mustBigHex(text: "0x7fffffffffff000000000000")
  let knuthB = mustBigHex(text: "0x800000ffffff")
  let DivRem(knuthQ, knuthR) = match bigint.divRem(left: knuthA, right: knuthB) {
    Ok(pair) => pair,
    Err(_) => panic("knuth stress"),
  }
  expect(
    condition: bigint.eq(
      left: bigint.add(left: bigint.mul(left: knuthQ, right: knuthB), right: knuthR),
      right: knuthA,
    ) && bigint.lt(left: knuthR, right: knuthB),
    label: "big knuth qHat correction",
  )

  // GCD test with known factor.
  let factor = mustBig(text: "98765432109876543210987654321")
  let g1 = bigint.mul(left: factor, right: mustBig(text: "1000000007"))
  let g2 = bigint.mul(left: bigint.neg(of: factor), right: mustBig(text: "1000000009"))
  let gRes = bigint.gcd(left: g1, right: g2)
  expect(condition: bigint.eq(left: gRes, right: factor), label: "big gcd")

  // Emit oracle lines for Node.js native BigInt verification!
  log.info(message: `ORACLE_BIG_SUM256=${bigint.toString(of: sum256)}`)
  log.info(message: `ORACLE_BIG_DIFF256=${bigint.toString(of: diff256)}`)
  log.info(message: `ORACLE_BIG_PROD256=${bigint.toString(of: prod256)}`)
  log.info(message: `ORACLE_BIG_AND256=${bigint.toString(of: and256)}`)
  log.info(message: `ORACLE_BIG_OR256=${bigint.toString(of: or256)}`)
  log.info(message: `ORACLE_BIG_XOR256=${bigint.toString(of: xor256)}`)
  log.info(message: `ORACLE_BIG_NEGAND=${bigint.toString(of: negAnd)}`)
  log.info(message: `ORACLE_BIG_NEGSHR=${bigint.toString(of: negShr)}`)
  log.info(message: `ORACLE_BIG_SHL73=${bigint.toHex(of: shl73)}`)
  log.info(message: `ORACLE_BIG_1024_Q=${bigint.toString(of: bigQ)}`)
  log.info(message: `ORACLE_BIG_1024_R=${bigint.toString(of: bigR)}`)
  log.info(message: `ORACLE_BIG_KNUTH_Q=${bigint.toHex(of: knuthQ)}`)
  log.info(message: `ORACLE_BIG_KNUTH_R=${bigint.toHex(of: knuthR)}`)
  log.info(message: `bigint: ok`)
  return void
}

// ============================================================================
// 5. Decimal verification (0.1+0.2, high-precision finance, all 6 rounding modes)
// ============================================================================

function mustDec(text: String): Decimal {
  return match decimal.fromString(of: text) {
    Ok(v) => v,
    Err(_) => panic(`bad decimal literal: ${text}`),
  }
}

function roundStr(value: String, scale: Int, mode: RoundingMode): String {
  let d = mustDec(text: value)
  return match decimal.round(of: d, scale: scale, mode: mode) {
    Ok(rounded) => decimal.toString(of: rounded),
    Err(_) => panic(`round failed for ${value}`),
  }
}

function verifyDecimalSuite(): void {
  // Exact 0.1 + 0.2 == 0.3 (zero binary float drift!).
  let d01 = mustDec(text: "0.1")
  let d02 = mustDec(text: "0.2")
  let d03 = mustDec(text: "0.3")
  let sum03 = decimal.add(left: d01, right: d02)
  expect(condition: decimal.eq(left: sum03, right: d03), label: "dec 0.1 + 0.2 == 0.3")
  expect(condition: decimal.toString(of: sum03) == "0.3", label: "dec 0.1+0.2 str")

  // High-precision financial calculation exceeding IEEE-754 double precision!
  let finA = mustDec(text: "10000000000000000.01")
  let finB = mustDec(text: "0.02")
  let finSum = decimal.add(left: finA, right: finB)
  expect(
    condition: decimal.toString(of: finSum) == "10000000000000000.03",
    label: "dec high precision finance add",
  )

  // Scientific notation, trailing zeros, normalization, equality across scales.
  expect(condition: decimal.toString(of: mustDec(text: "1e-6")) == "0.000001", label: "dec 1e-6")
  expect(condition: decimal.toString(of: mustDec(text: "1.25E+4")) == "12500", label: "dec 1.25E+4")
  expect(condition: decimal.toString(of: mustDec(text: "-123.450")) == "-123.450", label: "dec -123.450")
  expect(
    condition: decimal.toString(of: decimal.normalize(of: mustDec(text: "-123.450"))) == "-123.45",
    label: "dec normalize -123.450",
  )
  expect(
    condition: decimal.toString(of: decimal.normalize(of: mustDec(text: "0.000"))) == "0",
    label: "dec normalize 0.000",
  )
  expect(
    condition: decimal.eq(left: mustDec(text: "1.50"), right: mustDec(text: "1.5")),
    label: "dec eq across scales",
  )
  expect(
    condition: decimal.scale(of: mustDec(text: "1.50")) == 2,
    label: "dec scale 2",
  )

  // Reject invalid syntax / NaN / Infinity.
  expect(condition: match decimal.fromString(of: "NaN") { Err(_) => true, Ok(_) => false }, label: "dec NaN")
  expect(condition: match decimal.fromString(of: "Infinity") { Err(_) => true, Ok(_) => false }, label: "dec Inf")
  expect(condition: match decimal.fromString(of: "") { Err(_) => true, Ok(_) => false }, label: "dec empty")
  expect(condition: match decimal.fromString(of: "1.2.3") { Err(_) => true, Ok(_) => false }, label: "dec 1.2.3")
  expect(condition: match decimal.fromString(of: "1e") { Err(_) => true, Ok(_) => false }, label: "dec 1e")

  // All 6 rounding modes on positive & negative half-ties: 2.5, 3.5, -2.5, -3.5!
  // HalfEven: 2, 4, -2, -4
  expect(condition: roundStr(value: "2.5", scale: 0, mode: HalfEven) == "2", label: "HalfEven 2.5")
  expect(condition: roundStr(value: "3.5", scale: 0, mode: HalfEven) == "4", label: "HalfEven 3.5")
  expect(condition: roundStr(value: "-2.5", scale: 0, mode: HalfEven) == "-2", label: "HalfEven -2.5")
  expect(condition: roundStr(value: "-3.5", scale: 0, mode: HalfEven) == "-4", label: "HalfEven -3.5")

  // HalfUp: 3, 4, -3, -4
  expect(condition: roundStr(value: "2.5", scale: 0, mode: HalfUp) == "3", label: "HalfUp 2.5")
  expect(condition: roundStr(value: "3.5", scale: 0, mode: HalfUp) == "4", label: "HalfUp 3.5")
  expect(condition: roundStr(value: "-2.5", scale: 0, mode: HalfUp) == "-3", label: "HalfUp -2.5")
  expect(condition: roundStr(value: "-3.5", scale: 0, mode: HalfUp) == "-4", label: "HalfUp -3.5")

  // HalfDown: 2, 3, -2, -3
  expect(condition: roundStr(value: "2.5", scale: 0, mode: HalfDown) == "2", label: "HalfDown 2.5")
  expect(condition: roundStr(value: "3.5", scale: 0, mode: HalfDown) == "3", label: "HalfDown 3.5")
  expect(condition: roundStr(value: "-2.5", scale: 0, mode: HalfDown) == "-2", label: "HalfDown -2.5")
  expect(condition: roundStr(value: "-3.5", scale: 0, mode: HalfDown) == "-3", label: "HalfDown -3.5")

  // Floor: 2, 3, -3, -4 (and -0.1 -> -1)
  expect(condition: roundStr(value: "2.5", scale: 0, mode: Floor) == "2", label: "Floor 2.5")
  expect(condition: roundStr(value: "3.5", scale: 0, mode: Floor) == "3", label: "Floor 3.5")
  expect(condition: roundStr(value: "-2.5", scale: 0, mode: Floor) == "-3", label: "Floor -2.5")
  expect(condition: roundStr(value: "-3.5", scale: 0, mode: Floor) == "-4", label: "Floor -3.5")
  expect(condition: roundStr(value: "-0.1", scale: 0, mode: Floor) == "-1", label: "Floor -0.1")

  // Ceiling: 3, 4, -2, -3 (and 0.1 -> 1)
  expect(condition: roundStr(value: "2.5", scale: 0, mode: Ceiling) == "3", label: "Ceiling 2.5")
  expect(condition: roundStr(value: "3.5", scale: 0, mode: Ceiling) == "4", label: "Ceiling 3.5")
  expect(condition: roundStr(value: "-2.5", scale: 0, mode: Ceiling) == "-2", label: "Ceiling -2.5")
  expect(condition: roundStr(value: "-3.5", scale: 0, mode: Ceiling) == "-3", label: "Ceiling -3.5")
  expect(condition: roundStr(value: "0.1", scale: 0, mode: Ceiling) == "1", label: "Ceiling 0.1")

  // Truncate: 2, 3, -2, -3
  expect(condition: roundStr(value: "2.5", scale: 0, mode: Truncate) == "2", label: "Truncate 2.5")
  expect(condition: roundStr(value: "3.5", scale: 0, mode: Truncate) == "3", label: "Truncate 3.5")
  expect(condition: roundStr(value: "-2.5", scale: 0, mode: Truncate) == "-2", label: "Truncate -2.5")
  expect(condition: roundStr(value: "-3.5", scale: 0, mode: Truncate) == "-3", label: "Truncate -3.5")

  // divRounded & division by zero rejection & rescale.
  let oneThird = match decimal.divRounded(
    left: decimal.one,
    right: decimal.fromInt(of: 3),
    scale: 6,
    mode: HalfEven,
  ) {
    Ok(v) => v,
    Err(_) => panic("dec 1/3"),
  }
  expect(condition: decimal.toString(of: oneThird) == "0.333333", label: "dec 1/3 scale 6")
  let twoThirds = match decimal.divRounded(
    left: decimal.fromInt(of: 2),
    right: decimal.fromInt(of: 3),
    scale: 6,
    mode: HalfUp,
  ) {
    Ok(v) => v,
    Err(_) => panic("dec 2/3"),
  }
  expect(condition: decimal.toString(of: twoThirds) == "0.666667", label: "dec 2/3 scale 6")
  expect(
    condition: match decimal.divRounded(
      left: decimal.one,
      right: decimal.zero,
      scale: 2,
      mode: HalfEven,
    ) {
      Err(DivideByZero) => true,
      _ => false,
    },
    label: "dec div by zero",
  )
  let rescaledUp = match decimal.rescale(
    of: mustDec(text: "42.5"),
    scale: 4,
    mode: HalfEven,
  ) {
    Ok(v) => v,
    Err(_) => panic("dec rescale up"),
  }
  expect(condition: decimal.toString(of: rescaledUp) == "42.5000", label: "dec rescale up")
  let prodDec = decimal.mul(left: mustDec(text: "19.99"), right: mustDec(text: "1.0825"))
  let prodRounded = match decimal.round(of: prodDec, scale: 2, mode: HalfEven) {
    Ok(v) => v,
    Err(_) => panic("dec tax round"),
  }
  expect(condition: decimal.toString(of: prodRounded) == "21.64", label: "dec tax mul+round")

  log.info(message: `decimal: ok fin=${decimal.toString(of: finSum)} tax=${decimal.toString(of: prodRounded)}`)
  return void
}

export function main(): Int {
  verifyVectorSuite()
  verifyByteBuilderSuite()
  verifyU64I64Suite()
  verifyBigIntSuite()
  verifyDecimalSuite()
  log.info(message: "ALL_TRACK_P5_PASSED")
  return 0
}

test "vector persistent trie operations" {
  verifyVectorSuite()
  return true
}

test "byte_builder linear binary assembly" {
  verifyByteBuilderSuite()
  return true
}

test "u64 and i64 full 64-bit arithmetic and bitwise" {
  verifyU64I64Suite()
  return true
}

test "bigint arbitrary-precision 256-bit and 1024-bit operations" {
  verifyBigIntSuite()
  return true
}

test "decimal exact financial arithmetic and all 6 rounding modes" {
  verifyDecimalSuite()
  return true
}
