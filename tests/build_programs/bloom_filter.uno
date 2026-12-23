import "uno:bloom" as bloom
import { type BloomFilter, Absent, Empty, MaybePresent, NonEmpty } from "uno:bloom"
import "uno:bytes" as bytes
import "uno:int" as int

type Failure = Failure(message: String)

function require(condition: Bool, message: String): Result<Int, Failure> {
  return condition ? Ok(0) : Err(Failure(message: message))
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
  try require(condition: bloom.state(filter: bloom.empty) == Empty, message: "empty must be Empty")
  try require(condition: bloom.bitCount(filter: bloom.empty) == 0, message: "empty bitCount must be 0")
  try require(condition: bloom.checkString(filter: bloom.empty, item: "") == Absent, message: "empty must not contain empty string")
  try require(condition: bloom.checkString(filter: bloom.empty, item: "abc") == Absent, message: "empty must not contain abc")

  let loaded = insertRange(filter: bloom.empty, from: 0, to: 50)
  try require(condition: bloom.state(filter: loaded) == NonEmpty, message: "loaded must be NonEmpty")
  try require(condition: bloom.bitCount(filter: loaded) >= 50, message: "loaded bitCount too low")
  let present = countHits(filter: loaded, prefix: "user-", from: 0, to: 50, hits: 0)
  try require(condition: present == 50, message: "false negative detected")
  let falsePositives = countHits(filter: loaded, prefix: "other-", from: 0, to: 500, hits: 0)
  try require(condition: falsePositives < 35, message: "false positive rate exceeded 7%")

  let left = bloom.fromStrings(items: ["", "a", "ab", "1234567", "12345678", "123456789"])
  let right = bloom.insert(filter: bloom.empty, item: bytes.fromIntList(of: [0, 1, 255, 128, 42]))
  let both = bloom.union(left: left, right: right)
  try require(condition: bloom.checkString(filter: both, item: "") == MaybePresent, message: "union missing empty")
  try require(condition: bloom.checkString(filter: both, item: "12345678") == MaybePresent, message: "union missing 8-byte")
  try require(condition: bloom.check(filter: both, item: bytes.fromIntList(of: [0, 1, 255, 128, 42])) == MaybePresent, message: "union missing raw bytes")
  try require(condition: bloom.checkString(filter: both, item: "not-in-either") == Absent, message: "unexpected hit on tiny filter")

  return Ok(0)
}
