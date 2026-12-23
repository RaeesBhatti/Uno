// uno:bloom — immutable 512-bit Bloom filter (k = 3 double-hashed probes).
//
// Zero false negatives; ~1.6% false-positive rate at 50 items, ~8.7% at 100 items,
// and 0% when empty. Fits in eight 64-bit words, making it inexpensive to copy
// and publish across threads via `posix:sync.SnapshotWriter`.

import "uno:bytes" as bytes
import { type Bytes } from "uno:bytes"
import "uno:list" as list
import "uno:u64" as u64
import { type U64 } from "uno:u64"

/// A 512-bit immutable Bloom filter.
export type BloomFilter = BloomFilter(
  private w0: U64,
  private w1: U64,
  private w2: U64,
  private w3: U64,
  private w4: U64,
  private w5: U64,
  private w6: U64,
  private w7: U64,
)

/// Whether a filter holds any bits at all.
export type BloomState =
  | Empty
  | NonEmpty

/// Probabilistic membership test result: `Absent` is exact; `MaybePresent` may be a false positive.
export type BloomPresence =
  | Absent
  | MaybePresent

/// An empty filter; `check` always returns `Absent`.
export let empty: BloomFilter = BloomFilter(
  w0: u64.zero,
  w1: u64.zero,
  w2: u64.zero,
  w3: u64.zero,
  w4: u64.zero,
  w5: u64.zero,
  w6: u64.zero,
  w7: u64.zero,
)

/// Whether no items have been inserted.
export function state(filter: BloomFilter): BloomState {
  let BloomFilter(w0, w1, w2, w3, w4, w5, w6, w7) = filter
  let any = u64.bitOr(
    left: u64.bitOr(left: u64.bitOr(left: w0, right: w1), right: u64.bitOr(left: w2, right: w3)),
    right: u64.bitOr(left: u64.bitOr(left: w4, right: w5), right: u64.bitOr(left: w6, right: w7)),
  )
  return u64.eq(left: any, right: u64.zero) ? Empty : NonEmpty
}

/// Bitwise union of two filters: contains every element present in either input.
export function union(left: BloomFilter, right: BloomFilter): BloomFilter {
  let BloomFilter(a0, a1, a2, a3, a4, a5, a6, a7) = left
  let BloomFilter(b0, b1, b2, b3, b4, b5, b6, b7) = right
  return BloomFilter(
    w0: u64.bitOr(left: a0, right: b0),
    w1: u64.bitOr(left: a1, right: b1),
    w2: u64.bitOr(left: a2, right: b2),
    w3: u64.bitOr(left: a3, right: b3),
    w4: u64.bitOr(left: a4, right: b4),
    w5: u64.bitOr(left: a5, right: b5),
    w6: u64.bitOr(left: a6, right: b6),
    w7: u64.bitOr(left: a7, right: b7),
  )
}

/// Number of bits set in `filter` (0..512).
export function bitCount(filter: BloomFilter): Int {
  let BloomFilter(w0, w1, w2, w3, w4, w5, w6, w7) = filter
  return add(
    left: add(left: add(left: u64.popCount(of: w0), right: u64.popCount(of: w1)), right: add(left: u64.popCount(of: w2), right: u64.popCount(of: w3))),
    right: add(left: add(left: u64.popCount(of: w4), right: u64.popCount(of: w5)), right: add(left: u64.popCount(of: w6), right: u64.popCount(of: w7))),
  )
}

/// Insert raw bytes into `filter`.
export function insert(filter: BloomFilter, item: Bytes): BloomFilter {
  let Pair(h1, h2) = hashPair(data: item)
  let p0 = probe(base: h1, step: h2, k: 0)
  let p1 = probe(base: h1, step: h2, k: 1)
  let p2 = probe(base: h1, step: h2, k: 2)
  return setBit(filter: setBit(filter: setBit(filter: filter, index: p0), index: p1), index: p2)
}

/// Insert a UTF-8 string into `filter`.
export function insertString(filter: BloomFilter, item: String): BloomFilter {
  return insert(filter: filter, item: bytes.fromUtf8(of: item))
}

/// Build a filter containing every string in `items`.
export function fromStrings(items: List<String>): BloomFilter {
  return list.fold(
    over: items,
    from: empty,
    with: (acc: BloomFilter, item: String) => insertString(filter: acc, item: item),
  )
}

/// `Absent` guarantees `item` was never inserted; `MaybePresent` means it may have been inserted.
export function check(filter: BloomFilter, item: Bytes): BloomPresence {
  if (state(filter: filter) == Empty) {
    return Absent
  }
  let Pair(h1, h2) = hashPair(data: item)
  if (bitState(filter: filter, index: probe(base: h1, step: h2, k: 0)) == BitClear) {
    return Absent
  }
  if (bitState(filter: filter, index: probe(base: h1, step: h2, k: 1)) == BitClear) {
    return Absent
  }
  return bitState(filter: filter, index: probe(base: h1, step: h2, k: 2)) == BitSet ? MaybePresent : Absent
}

/// `Absent` guarantees `item` was never inserted; `MaybePresent` means it may have been inserted.
export function checkString(filter: BloomFilter, item: String): BloomPresence {
  return check(filter: filter, item: bytes.fromUtf8(of: item))
}

// ---------------------------------------------------------------------------
// Hashing & bit indexing (8-byte word hashing + SplitMix64 finalizer)

type Pair = Pair(h1: U64, h2: U64)
type Bit = | BitClear | BitSet

let fnvOffset: U64 = parseHex(text: "cbf29ce484222325")
let fnvPrime: U64 = parseHex(text: "00000100000001b3")
let mix1: U64 = parseHex(text: "bf58476d1ce4e5b9")
let mix2: U64 = parseHex(text: "94d049bb133111eb")
let salt2: U64 = parseHex(text: "9e3779b97f4a7c15")
let mask511: U64 = parseHex(text: "00000000000001ff")
let mask63: U64 = parseHex(text: "000000000000003f")
let mask7: U64 = parseHex(text: "0000000000000007")

function parseHex(text: String): U64 {
  return match u64.fromHex(of: text) | Ok(value) => value | Err(_) => panic("bloom constant")
}

function add(left: Int, right: Int): Int {
  return match left + right | Ok(value) => value | Err(_) => panic("bloom int overflow")
}

function splitMix(seed: U64): U64 {
  let x1 = u64.wrappingMul(left: u64.bitXor(left: seed, right: shiftRight(value: seed, by: 30)), right: mix1)
  let x2 = u64.wrappingMul(left: u64.bitXor(left: x1, right: shiftRight(value: x1, by: 27)), right: mix2)
  return u64.bitXor(left: x2, right: shiftRight(value: x2, by: 31))
}

function shiftRight(value: U64, by: Int): U64 {
  return match u64.logicalShiftRight(of: value, by: by) | Ok(shifted) => shifted | Err(_) => panic("bloom shift out of range")
}

function shiftLeft(value: U64, by: Int): U64 {
  return match u64.shiftLeft(of: value, by: by) | Ok(shifted) => shifted | Err(_) => panic("bloom shift out of range")
}

function u64FromInt(value: Int): U64 {
  return match u64.fromInt(of: value) | Ok(v) => v | Err(_) => panic("bloom u64 out of range")
}

function u64ToInt(value: U64): Int {
  return match u64.toInt(of: value) | Ok(v) => v | Err(_) => panic("bloom int out of range")
}

function hashWords(data: Bytes, at: Int, length: Int, acc: U64): U64 {
  let next = add(left: at, right: 8)
  if (next <= length) {
    return match u64.readBytesLe(of: data, at: at) {
      Ok(word) => {
        let mixed = u64.wrappingMul(left: u64.bitXor(left: acc, right: word), right: fnvPrime)
        let folded = u64.bitXor(left: mixed, right: shiftRight(value: mixed, by: 32))
        produce hashWords(data: data, at: next, length: length, acc: folded)
      },
      Err(_) => panic("bloom word read out of range"),
    }
  }
  return hashTail(data: data, at: at, length: length, acc: acc)
}

function hashTail(data: Bytes, at: Int, length: Int, acc: U64): U64 {
  if (at >= length) {
    return acc
  }
  return match bytes.readU8(of: data, at: at) {
    Ok(byte) => hashTail(
      data: data,
      at: add(left: at, right: 1),
      length: length,
      acc: u64.wrappingMul(left: u64.bitXor(left: acc, right: u64FromInt(value: byte)), right: fnvPrime),
    ),
    Err(_) => panic("bloom tail read out of range"),
  }
}

function hashPair(data: Bytes): Pair {
  let len = bytes.length(of: data)
  let raw = hashWords(data: data, at: 0, length: len, acc: u64.bitXor(left: fnvOffset, right: u64FromInt(value: len)))
  let h1 = splitMix(seed: raw)
  let h2 = u64.bitOr(left: splitMix(seed: u64.wrappingAdd(left: raw, right: salt2)), right: u64.one)
  return Pair(h1: h1, h2: h2)
}

function probe(base: U64, step: U64, k: Int): Int {
  let mixed = u64.wrappingAdd(left: base, right: u64.wrappingMul(left: step, right: u64FromInt(value: k)))
  return u64ToInt(value: u64.bitAnd(left: mixed, right: mask511))
}

function wordIndex(index: Int): Int {
  return u64ToInt(value: u64.bitAnd(left: shiftRight(value: u64FromInt(value: index), by: 6), right: mask7))
}

function bitMask(index: Int): U64 {
  let bit = u64ToInt(value: u64.bitAnd(left: u64FromInt(value: index), right: mask63))
  return shiftLeft(value: u64.one, by: bit)
}

function setBit(filter: BloomFilter, index: Int): BloomFilter {
  let BloomFilter(w0, w1, w2, w3, w4, w5, w6, w7) = filter
  let mask = bitMask(index: index)
  return match wordIndex(index: index) {
    0 => BloomFilter(w0: u64.bitOr(left: w0, right: mask), w1: w1, w2: w2, w3: w3, w4: w4, w5: w5, w6: w6, w7: w7),
    1 => BloomFilter(w0: w0, w1: u64.bitOr(left: w1, right: mask), w2: w2, w3: w3, w4: w4, w5: w5, w6: w6, w7: w7),
    2 => BloomFilter(w0: w0, w1: w1, w2: u64.bitOr(left: w2, right: mask), w3: w3, w4: w4, w5: w5, w6: w6, w7: w7),
    3 => BloomFilter(w0: w0, w1: w1, w2: w2, w3: u64.bitOr(left: w3, right: mask), w4: w4, w5: w5, w6: w6, w7: w7),
    4 => BloomFilter(w0: w0, w1: w1, w2: w2, w3: w3, w4: u64.bitOr(left: w4, right: mask), w5: w5, w6: w6, w7: w7),
    5 => BloomFilter(w0: w0, w1: w1, w2: w2, w3: w3, w4: w4, w5: u64.bitOr(left: w5, right: mask), w6: w6, w7: w7),
    6 => BloomFilter(w0: w0, w1: w1, w2: w2, w3: w3, w4: w4, w5: w5, w6: u64.bitOr(left: w6, right: mask), w7: w7),
    _ => BloomFilter(w0: w0, w1: w1, w2: w2, w3: w3, w4: w4, w5: w5, w6: w6, w7: u64.bitOr(left: w7, right: mask)),
  }
}

function bitState(filter: BloomFilter, index: Int): Bit {
  let BloomFilter(w0, w1, w2, w3, w4, w5, w6, w7) = filter
  let word = match wordIndex(index: index) {
    0 => w0,
    1 => w1,
    2 => w2,
    3 => w3,
    4 => w4,
    5 => w5,
    6 => w6,
    _ => w7,
  }
  return u64.eq(left: u64.bitAnd(left: word, right: bitMask(index: index)), right: u64.zero) ? BitClear : BitSet
}
