import "uno:bloom" as bloom
import { type BloomFilter, Absent, Empty, MaybePresent, NonEmpty } from "uno:bloom"
import "uno:bytes" as bytes
import "uno:int" as int
import "uno:string" as string

type Failure = Failure(message: String)

type Verdict =
  | Holds
  | Broken

function require(condition: Verdict, message: String): Result<void, Failure> {
  return condition == Holds ? Ok(void) : Err(Failure(message: message))
}

function insertRange(filter: BloomFilter, from: Int, to: Int): BloomFilter {
  if (from >= to) {
    return filter
  }
  let next = match from + 1 | Ok(n) => n | Err(_) => to
  return insertRange(
    filter: bloom.insertString(filter: filter, item: "user-" + int.toString(of: from) + "-0000-1111-2222-333333333333"),
    from: next,
    to: to,
  )
}

function countHits(filter: BloomFilter, prefix: String, from: Int, to: Int, hits: Int): Int {
  if (from >= to) {
    return hits
  }
  let next = match from + 1 | Ok(n) => n | Err(_) => to
  let found = bloom.checkString(filter: filter, item: prefix + int.toString(of: from) + "-0000-1111-2222-333333333333") == MaybePresent
  let nextHits = found ? (match hits + 1 | Ok(h) => h | Err(_) => hits) : hits
  return countHits(filter: filter, prefix: prefix, from: next, to: to, hits: nextHits)
}

export function main(): Result<Int, Failure> {
  try require(condition: bloom.state(filter: bloom.empty) == Empty ? Holds : Broken, message: "empty must be Empty")
  try require(condition: bloom.bitCount(filter: bloom.empty) == 0 ? Holds : Broken, message: "empty bitCount must be 0")
  try require(condition: bloom.checkString(filter: bloom.empty, item: "") == Absent ? Holds : Broken, message: "empty must not contain empty string")
  try require(condition: bloom.checkString(filter: bloom.empty, item: "abc") == Absent ? Holds : Broken, message: "empty must not contain abc")

  let loaded = insertRange(filter: bloom.empty, from: 0, to: 50)
  try require(condition: bloom.state(filter: loaded) == NonEmpty ? Holds : Broken, message: "loaded must be NonEmpty")
  try require(condition: bloom.bitCount(filter: loaded) >= 50 ? Holds : Broken, message: "loaded bitCount too low")
  let present = countHits(filter: loaded, prefix: "user-", from: 0, to: 50, hits: 0)
  try require(condition: present == 50 ? Holds : Broken, message: "false negative detected")
  let falsePositives = countHits(filter: loaded, prefix: "other-", from: 0, to: 500, hits: 0)
  try require(condition: falsePositives < 35 ? Holds : Broken, message: "false positive rate exceeded 7%")

  let left = bloom.fromStrings(items: ["", "a", "ab", "1234567", "12345678", "123456789"])
  let right = bloom.insert(filter: bloom.empty, item: bytes.fromIntList(of: [0, 1, 255, 128, 42]))
  let both = bloom.union(left: left, right: right)
  try require(condition: bloom.checkString(filter: both, item: "") == MaybePresent ? Holds : Broken, message: "union missing empty")
  try require(condition: bloom.checkString(filter: both, item: "12345678") == MaybePresent ? Holds : Broken, message: "union missing 8-byte")
  try require(condition: bloom.check(filter: both, item: bytes.fromIntList(of: [0, 1, 255, 128, 42])) == MaybePresent ? Holds : Broken, message: "union missing raw bytes")
  try require(condition: bloom.checkString(filter: both, item: "not-in-either") == Absent ? Holds : Broken, message: "unexpected hit on tiny filter")

  // Structured keys varying at word-boundary top bytes (7 and 15) must not systematically collide.
  let alphabet = "0123456789abcdefghijklmnopqrstuvwxyz"
  let structured = insertStructured(filter: bloom.empty, alphabet: alphabet, index: 0, limit: 36)
  let structuredPresent = countStructuredHits(filter: structured, alphabet: alphabet, a: 0, b: 0, hits: 0)
  try require(condition: structuredPresent >= 36 ? Holds : Broken, message: "structured key false negative")
  try require(condition: structuredPresent < 75 ? Holds : Broken, message: "structured key false positive rate too high")

  // Paired sign-bit flips at byte 7 and byte 15 must not cancel.
  let pairA = bytes.fromIntList(of: [0, 0, 0, 0, 0, 0, 0, 64, 0, 0, 0, 0, 0, 0, 0, 64])
  let pairB = bytes.fromIntList(of: [0, 0, 0, 0, 0, 0, 0, 192, 0, 0, 0, 0, 0, 0, 0, 192])
  let one = bloom.insert(filter: bloom.empty, item: pairA)
  try require(condition: bloom.check(filter: one, item: pairA) == MaybePresent ? Holds : Broken, message: "pairA missing")
  try require(condition: bloom.check(filter: one, item: pairB) == Absent ? Holds : Broken, message: "sign-bit pair collided")

  return Ok(0)
}

function structuredKey(alphabet: String, a: Int, b: Int): String {
  let ca = string.slice(of: alphabet, from: a, to: match a + 1 | Ok(n) => n | Err(_) => a)
  let cb = string.slice(of: alphabet, from: b, to: match b + 1 | Ok(n) => n | Err(_) => b)
  return "region-" + ca + "/shard-" + cb
}

function insertStructured(filter: BloomFilter, alphabet: String, index: Int, limit: Int): BloomFilter {
  if (index >= limit) {
    return filter
  }
  let next = match index + 1 | Ok(n) => n | Err(_) => limit
  return insertStructured(
    filter: bloom.insertString(filter: filter, item: structuredKey(alphabet: alphabet, a: index, b: index)),
    alphabet: alphabet,
    index: next,
    limit: limit,
  )
}

function countStructuredHits(filter: BloomFilter, alphabet: String, a: Int, b: Int, hits: Int): Int {
  if (a >= 36) {
    return hits
  }
  if (b >= 36) {
    return countStructuredHits(filter: filter, alphabet: alphabet, a: match a + 1 | Ok(n) => n | Err(_) => 36, b: 0, hits: hits)
  }
  let found = bloom.checkString(filter: filter, item: structuredKey(alphabet: alphabet, a: a, b: b)) == MaybePresent
  let nextHits = found ? (match hits + 1 | Ok(h) => h | Err(_) => hits) : hits
  return countStructuredHits(filter: filter, alphabet: alphabet, a: a, b: match b + 1 | Ok(n) => n | Err(_) => 36, hits: nextHits)
}
