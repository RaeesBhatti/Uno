// Portable hash algorithms for the POSIX implementation of uno:crypto.
// The only host-shaped object is explicit caller-owned uint32_t workspace;
// all algorithm state, padding, validation, and ownership live in Uno.

import "uno:bytes"
import { type Bytes } from "uno:bytes"
import "uno:list" as list
import "uno:u32" as u32

extern "<stdint.h>" for posix {
  type "uint32_t" as HostWord(value: Int)

  storage "uint32_t" array as =WordSchedule {
    zeroed as allocateSchedule(capacity: Int): =WordSchedule
    get index as scheduleWord(
      of: *WordSchedule,
      index: Int,
    ): HostWord
    set index as setScheduleWord(
      of: *WordSchedule,
      index: Int,
      value: HostWord,
    ): void
    end as releaseSchedule(of: =WordSchedule): void
  }
}

type Sha1State = Sha1State(a: U32, b: U32, c: U32, d: U32, e: U32)
type Sha256State = Sha256State(
  a: U32,
  b: U32,
  c: U32,
  d: U32,
  e: U32,
  f: U32,
  g: U32,
  h: U32,
)

type PreparedHmacKey = ShortHmacKey(bytes: Bytes) | HashedHmacKey(words: Sha256State)

type =ScheduledSha1 = ScheduledSha1(schedule: =WordSchedule, state: Sha1State)
type =ScheduledSha256 = ScheduledSha256(schedule: =WordSchedule, state: Sha256State)

let sha1InitialState: Sha1State = Sha1State(
  a: 0x67452301,
  b: 0xefcdab89,
  c: 0x98badcfe,
  d: 0x10325476,
  e: 0xc3d2e1f0,
)

let sha256InitialState: Sha256State = Sha256State(
  a: 0x6a09e667,
  b: 0xbb67ae85,
  c: 0x3c6ef372,
  d: 0xa54ff53a,
  e: 0x510e527f,
  f: 0x9b05688c,
  g: 0x1f83d9ab,
  h: 0x5be0cd19,
)

export function sha1(of: Bytes): Bytes {
  let =schedule = allocateSchedule(capacity: 90)
  let ScheduledSha1(=completeSchedule, state) = sha1Blocks(
    schedule: schedule,
    input: of,
    blockStart: 0,
    totalBytes: paddedLength(dataLength: bytes.length(of: of), prefixLength: 0),
    state: sha1InitialState,
  )
  releaseSchedule(of: completeSchedule)
  return sha1Bytes(state: state)
}

export function sha256(of: Bytes): Bytes {
  let state = sha256Words(of: of)
  return sha256Bytes(state: state)
}

export function hmacSha256(key: Bytes, data: Bytes): Bytes {
  let prepared = prepareHmacKey(key: key)
  let =schedule = allocateSchedule(capacity: 80)
  let ScheduledSha256(=completeSchedule, state) = hmacBytesWithSchedule(
    schedule: schedule,
    key: prepared,
    data: data,
  )
  releaseSchedule(of: completeSchedule)
  return sha256Bytes(state: state)
}

export function pbkdf2Sha256(
  password: Bytes,
  salt: Bytes,
  iterations: Int,
  keyLength: Int,
): Bytes {
  let =schedule = allocateSchedule(capacity: 80)
  let PbkdfResult(=completeSchedule, result) = derivePbkdfBlocks(
    schedule: schedule,
    key: prepareHmacKey(key: password),
    salt: salt,
    iterations: iterations,
    keyLength: keyLength,
    block: 1,
    produced: 0,
    reversed: [],
  )
  releaseSchedule(of: completeSchedule)
  return result
}

// PBKDF returns Bytes as ordinary state. Keeping it in a dedicated linear
// result prevents the schedule from escaping while avoiding any global state.
type =PbkdfResult = PbkdfResult(schedule: =WordSchedule, bytes: Bytes)

function sha256Words(of: Bytes): Sha256State {
  let =schedule = allocateSchedule(capacity: 80)
  let ScheduledSha256(=completeSchedule, state) = sha256Blocks(
    schedule: schedule,
    input: of,
    blockStart: 0,
    prefixLength: 0,
    totalBytes: paddedLength(dataLength: bytes.length(of: of), prefixLength: 0),
    state: sha256InitialState,
  )
  releaseSchedule(of: completeSchedule)
  return state
}

function sha1Blocks(
  schedule: =WordSchedule,
  input: Bytes,
  blockStart: Int,
  totalBytes: Int,
  state: Sha1State,
): =ScheduledSha1 {
  if (blockStart == totalBytes) {
    return ScheduledSha1(schedule: schedule, state: state)
  }
  let =loaded = loadPaddedWords(
    schedule: schedule,
    input: input,
    word: 0,
    blockStart: blockStart,
    prefixLength: 0,
    totalBytes: totalBytes,
  )
  let =extended = extendSha1(schedule: loaded, word: 16)
  let =initialized = initializeSha1Working(
    schedule: extended,
    state: state,
    word: 0,
  )
  let ScheduledSha1(=nextSchedule, working) = sha1Rounds(
    schedule: initialized,
    round: 0,
    state: state,
  )
  return sha1Blocks(
    schedule: nextSchedule,
    input: input,
    blockStart: exactAdd(left: blockStart, right: 64),
    totalBytes: totalBytes,
    state: working,
  )
}

function sha1Rounds(
  schedule: =WordSchedule,
  round: Int,
  state: Sha1State,
): =ScheduledSha1 {
  if (round == 80) {
    return ScheduledSha1(
      schedule: schedule,
      state: Sha1State(
        a: addWrap(left: state.a, right: wordFromInt(value: scheduleWord(of: *schedule, index: 80).value)),
        b: addWrap(left: state.b, right: wordFromInt(value: scheduleWord(of: *schedule, index: 81).value)),
        c: addWrap(left: state.c, right: wordFromInt(value: scheduleWord(of: *schedule, index: 82).value)),
        d: addWrap(left: state.d, right: wordFromInt(value: scheduleWord(of: *schedule, index: 83).value)),
        e: addWrap(left: state.e, right: wordFromInt(value: scheduleWord(of: *schedule, index: 84).value)),
      ),
    )
  }
  let a = wordFromInt(value: scheduleWord(of: *schedule, index: 80).value)
  let b = wordFromInt(value: scheduleWord(of: *schedule, index: 81).value)
  let c = wordFromInt(value: scheduleWord(of: *schedule, index: 82).value)
  let d = wordFromInt(value: scheduleWord(of: *schedule, index: 83).value)
  let e = wordFromInt(value: scheduleWord(of: *schedule, index: 84).value)
  let f = if (round < 20) {
    produce xor(left: and(left: b, right: c), right: and(
      left: not(of: b),
      right: d,
    ))
  } else if (round < 40) {
    produce xor(left: xor(left: b, right: c), right: d)
  } else if (round < 60) {
    produce xor(
      left: xor(
        left: and(left: b, right: c),
        right: and(left: b, right: d),
      ),
      right: and(left: c, right: d),
    )
  } else {
    produce xor(left: xor(left: b, right: c), right: d)
  }
  let constant = if (round < 20) {
    produce wordFromInt(value: 0x5a827999)
  } else if (round < 40) {
    produce wordFromInt(value: 0x6ed9eba1)
  } else if (round < 60) {
    produce wordFromInt(value: 0x8f1bbcdc)
  } else {
    produce wordFromInt(value: 0xca62c1d6)
  }
  let messageWord = wordFromInt(value: scheduleWord(of: *schedule, index: round).value)
  let next = addWrap(left: addWrap(
    left: addWrap(
      left: addWrap(left: u32.rotateLeft(of: a, by: 5), right: f),
      right: e,
    ),
    right: constant,
  ), right: messageWord)
  setScheduleWord(of: *schedule, index: 80, value: hostWord(of: next))
  setScheduleWord(of: *schedule, index: 81, value: hostWord(of: a))
  setScheduleWord(of: *schedule, index: 82, value: hostWord(of: u32.rotateLeft(of: b, by: 30)))
  setScheduleWord(of: *schedule, index: 83, value: hostWord(of: c))
  setScheduleWord(of: *schedule, index: 84, value: hostWord(of: d))
  return sha1Rounds(
    schedule: schedule,
    round: exactAdd(left: round, right: 1),
    state: state,
  )
}

function initializeSha1Working(
  schedule: =WordSchedule,
  state: Sha1State,
  word: Int,
): =WordSchedule {
  if (word == 5) {
    return schedule
  }
  let value = match word {
    0 => state.a, 1 => state.b, 2 => state.c, 3 => state.d, _ => state.e,
  }
  setScheduleWord(
    of: *schedule,
    index: exactAdd(left: 80, right: word),
    value: hostWord(of: value),
  )
  return initializeSha1Working(
    schedule: schedule,
    state: state,
    word: exactAdd(left: word, right: 1),
  )
}

function extendSha1(schedule: =WordSchedule, word: Int): =WordSchedule {
  if (word == 80) {
    return schedule
  }
  let third = wordFromInt(value: scheduleWord(of: *schedule, index: exactSub(left: word, right: 3)).value)
  let eighth = wordFromInt(value: scheduleWord(of: *schedule, index: exactSub(left: word, right: 8)).value)
  let fourteenth = wordFromInt(value: scheduleWord(of: *schedule, index: exactSub(left: word, right: 14)).value)
  let sixteenth = wordFromInt(value: scheduleWord(of: *schedule, index: exactSub(left: word, right: 16)).value)
  let value = u32.rotateLeft(
    of: xor(
      left: xor(left: third, right: eighth),
      right: xor(left: fourteenth, right: sixteenth),
    ),
    by: 1,
  )
  setScheduleWord(of: *schedule, index: word, value: hostWord(of: value))
  return extendSha1(schedule: schedule, word: exactAdd(left: word, right: 1))
}

function sha256Blocks(
  schedule: =WordSchedule,
  input: Bytes,
  blockStart: Int,
  prefixLength: Int,
  totalBytes: Int,
  state: Sha256State,
): =ScheduledSha256 {
  if (blockStart == totalBytes) {
    return ScheduledSha256(schedule: schedule, state: state)
  }
  let =loaded = loadPaddedWords(
    schedule: schedule,
    input: input,
    word: 0,
    blockStart: blockStart,
    prefixLength: prefixLength,
    totalBytes: totalBytes,
  )
  let =extended = extendSha256(schedule: loaded, word: 16)
  let =initialized = initializeSha256Working(
    schedule: extended,
    state: state,
    word: 0,
  )
  let ScheduledSha256(=nextSchedule, nextState) = sha256Rounds(
    schedule: initialized,
    round: 0,
    state: state,
  )
  return sha256Blocks(
    schedule: nextSchedule,
    input: input,
    blockStart: exactAdd(left: blockStart, right: 64),
    prefixLength: prefixLength,
    totalBytes: totalBytes,
    state: nextState,
  )
}

function sha256Rounds(
  schedule: =WordSchedule,
  round: Int,
  state: Sha256State,
): =ScheduledSha256 {
  if (round == 64) {
    return ScheduledSha256(
      schedule: schedule,
      state: Sha256State(
        a: addWrap(left: state.a, right: wordFromInt(value: scheduleWord(of: *schedule, index: 64).value)),
        b: addWrap(left: state.b, right: wordFromInt(value: scheduleWord(of: *schedule, index: 65).value)),
        c: addWrap(left: state.c, right: wordFromInt(value: scheduleWord(of: *schedule, index: 66).value)),
        d: addWrap(left: state.d, right: wordFromInt(value: scheduleWord(of: *schedule, index: 67).value)),
        e: addWrap(left: state.e, right: wordFromInt(value: scheduleWord(of: *schedule, index: 68).value)),
        f: addWrap(left: state.f, right: wordFromInt(value: scheduleWord(of: *schedule, index: 69).value)),
        g: addWrap(left: state.g, right: wordFromInt(value: scheduleWord(of: *schedule, index: 70).value)),
        h: addWrap(left: state.h, right: wordFromInt(value: scheduleWord(of: *schedule, index: 71).value)),
      ),
    )
  }
  let a = wordFromInt(value: scheduleWord(of: *schedule, index: 64).value)
  let b = wordFromInt(value: scheduleWord(of: *schedule, index: 65).value)
  let c = wordFromInt(value: scheduleWord(of: *schedule, index: 66).value)
  let d = wordFromInt(value: scheduleWord(of: *schedule, index: 67).value)
  let e = wordFromInt(value: scheduleWord(of: *schedule, index: 68).value)
  let f = wordFromInt(value: scheduleWord(of: *schedule, index: 69).value)
  let g = wordFromInt(value: scheduleWord(of: *schedule, index: 70).value)
  let h = wordFromInt(value: scheduleWord(of: *schedule, index: 71).value)
  let sum1 = xor(
    left: xor(
      left: u32.rotateRight(of: e, by: 6),
      right: u32.rotateRight(of: e, by: 11),
    ),
    right: u32.rotateRight(of: e, by: 25),
  )
  let choice = xor(
    left: and(left: e, right: f),
    right: and(left: not(of: e), right: g),
  )
  let temp1 = addWrap(
    left: addWrap(
      left: addWrap(
        left: addWrap(left: h, right: sum1),
        right: choice,
      ),
      right: wordFromInt(value: sha256Constant(round: round)),
    ),
    right: wordFromInt(value: scheduleWord(of: *schedule, index: round).value),
  )
  let sum0 = xor(
    left: xor(
      left: u32.rotateRight(of: a, by: 2),
      right: u32.rotateRight(of: a, by: 13),
    ),
    right: u32.rotateRight(of: a, by: 22),
  )
  let majority = xor(
    left: xor(
      left: and(left: a, right: b),
      right: and(left: a, right: c),
    ),
    right: and(left: b, right: c),
  )
  setScheduleWord(of: *schedule, index: 64, value: hostWord(of: addWrap(
    left: temp1,
    right: addWrap(left: sum0, right: majority),
  )))
  setScheduleWord(of: *schedule, index: 65, value: hostWord(of: a))
  setScheduleWord(of: *schedule, index: 66, value: hostWord(of: b))
  setScheduleWord(of: *schedule, index: 67, value: hostWord(of: c))
  setScheduleWord(of: *schedule, index: 68, value: hostWord(of: addWrap(left: d, right: temp1)))
  setScheduleWord(of: *schedule, index: 69, value: hostWord(of: e))
  setScheduleWord(of: *schedule, index: 70, value: hostWord(of: f))
  setScheduleWord(of: *schedule, index: 71, value: hostWord(of: g))
  return sha256Rounds(
    schedule: schedule,
    round: exactAdd(left: round, right: 1),
    state: state,
  )
}

function initializeSha256Working(
  schedule: =WordSchedule,
  state: Sha256State,
  word: Int,
): =WordSchedule {
  if (word == 8) {
    return schedule
  }
  setScheduleWord(
    of: *schedule,
    index: exactAdd(left: 64, right: word),
    value: hostWord(of: sha256Word(state: state, at: word)),
  )
  return initializeSha256Working(
    schedule: schedule,
    state: state,
    word: exactAdd(left: word, right: 1),
  )
}
function extendSha256(schedule: =WordSchedule, word: Int): =WordSchedule {
  if (word == 64) {
    return schedule
  }
  let earlier = wordFromInt(value: scheduleWord(
    of: *schedule,
    index: exactSub(left: word, right: 15),
  ).value)
  let recent = wordFromInt(value: scheduleWord(
    of: *schedule,
    index: exactSub(left: word, right: 2),
  ).value)
  let sigma0 = xor(
    left: xor(
      left: u32.rotateRight(of: earlier, by: 7),
      right: u32.rotateRight(of: earlier, by: 18),
    ),
    right: u32.logicalShiftRight(of: earlier, by: 3),
  )
  let sigma1 = xor(
    left: xor(
      left: u32.rotateRight(of: recent, by: 17),
      right: u32.rotateRight(of: recent, by: 19),
    ),
    right: u32.logicalShiftRight(of: recent, by: 10),
  )
  let sixteenth = wordFromInt(value: scheduleWord(
    of: *schedule,
    index: exactSub(left: word, right: 16),
  ).value)
  let seventh = wordFromInt(value: scheduleWord(
    of: *schedule,
    index: exactSub(left: word, right: 7),
  ).value)
  let value = addWrap(
    left: addWrap(
      left: addWrap(left: sixteenth, right: sigma0),
      right: seventh,
    ),
    right: sigma1,
  )
  setScheduleWord(of: *schedule, index: word, value: hostWord(of: value))
  return extendSha256(schedule: schedule, word: exactAdd(left: word, right: 1))
}
function loadPaddedWords(
  schedule: =WordSchedule,
  input: Bytes,
  word: Int,
  blockStart: Int,
  prefixLength: Int,
  totalBytes: Int,
): =WordSchedule {
  if (word == 16) {
    return schedule
  }
  let at = exactAdd(left: blockStart, right: exactMul(left: word, right: 4))
  let value = wordFromBytes(
    first: paddedByte(input: input, at: at, prefixLength: prefixLength, totalBytes: totalBytes),
    second: paddedByte(input: input, at: exactAdd(left: at, right: 1), prefixLength: prefixLength, totalBytes: totalBytes),
    third: paddedByte(input: input, at: exactAdd(left: at, right: 2), prefixLength: prefixLength, totalBytes: totalBytes),
    fourth: paddedByte(input: input, at: exactAdd(left: at, right: 3), prefixLength: prefixLength, totalBytes: totalBytes),
  )
  let =written = putScheduleWord(schedule: schedule, index: word, value: value)
  return loadPaddedWords(
    schedule: written,
    input: input,
    word: exactAdd(left: word, right: 1),
    blockStart: blockStart,
    prefixLength: prefixLength,
    totalBytes: totalBytes,
  )
}

function paddedByte(input: Bytes, at: Int, prefixLength: Int, totalBytes: Int): Int {
  let dataLength = bytes.length(of: input)
  let dataAt = exactSub(left: at, right: prefixLength)
  if (dataAt >= 0 && dataAt < dataLength) {
    return byteAt(input: input, at: dataAt)
  }
  if (dataAt == dataLength) {
    return 128
  }
  if (at >= exactSub(left: totalBytes, right: 8)) {
    return integerByte(
      value: exactMul(left: exactAdd(left: prefixLength, right: dataLength), right: 8),
      fromRight: exactSub(left: exactSub(left: totalBytes, right: 1), right: at),
    )
  }
  return 0
}

function prepareHmacKey(key: Bytes): PreparedHmacKey {
  if (bytes.length(of: key) <= 64) {
    return ShortHmacKey(bytes: key)
  }
  return HashedHmacKey(words: sha256Words(of: key))
}

function hmacBytesWithSchedule(
  schedule: =WordSchedule,
  key: PreparedHmacKey,
  data: Bytes,
): =ScheduledSha256 {
  let ScheduledSha256(=afterInnerPad, innerPrefix) = compressHmacPad(
    schedule: schedule,
    key: key,
    pad: 0x36,
    state: sha256InitialState,
  )
  let ScheduledSha256(=afterInner, inner) = sha256Blocks(
    schedule: afterInnerPad,
    input: data,
    blockStart: 64,
    prefixLength: 64,
    totalBytes: paddedLength(dataLength: bytes.length(of: data), prefixLength: 64),
    state: innerPrefix,
  )
  let ScheduledSha256(=afterOuterPad, outerPrefix) = compressHmacPad(
    schedule: afterInner,
    key: key,
    pad: 0x5c,
    state: sha256InitialState,
  )
  return compressDigestAfterPrefix(
    schedule: afterOuterPad,
    digest: inner,
    state: outerPrefix,
  )
}

function hmacWordsWithSchedule(
  schedule: =WordSchedule,
  key: PreparedHmacKey,
  data: Sha256State,
): =ScheduledSha256 {
  let ScheduledSha256(=afterInnerPad, innerPrefix) = compressHmacPad(
    schedule: schedule,
    key: key,
    pad: 0x36,
    state: sha256InitialState,
  )
  let ScheduledSha256(=afterInner, inner) = compressDigestAfterPrefix(
    schedule: afterInnerPad,
    digest: data,
    state: innerPrefix,
  )
  let ScheduledSha256(=afterOuterPad, outerPrefix) = compressHmacPad(
    schedule: afterInner,
    key: key,
    pad: 0x5c,
    state: sha256InitialState,
  )
  return compressDigestAfterPrefix(
    schedule: afterOuterPad,
    digest: inner,
    state: outerPrefix,
  )
}

function compressHmacPad(
  schedule: =WordSchedule,
  key: PreparedHmacKey,
  pad: Int,
  state: Sha256State,
): =ScheduledSha256 {
  let =loaded = loadHmacPad(schedule: schedule, key: key, pad: pad, word: 0)
  let =extended = extendSha256(schedule: loaded, word: 16)
  let =initialized = initializeSha256Working(
    schedule: extended,
    state: state,
    word: 0,
  )
  return sha256Rounds(schedule: initialized, round: 0, state: state)
}

function loadHmacPad(
  schedule: =WordSchedule,
  key: PreparedHmacKey,
  pad: Int,
  word: Int,
): =WordSchedule {
  if (word == 16) {
    return schedule
  }
  let at = exactMul(left: word, right: 4)
  let value = wordFromBytes(
    first: xorByte(left: hmacKeyByte(key: key, at: at), right: pad),
    second: xorByte(left: hmacKeyByte(key: key, at: exactAdd(left: at, right: 1)), right: pad),
    third: xorByte(left: hmacKeyByte(key: key, at: exactAdd(left: at, right: 2)), right: pad),
    fourth: xorByte(left: hmacKeyByte(key: key, at: exactAdd(left: at, right: 3)), right: pad),
  )
  let =written = putScheduleWord(schedule: schedule, index: word, value: value)
  return loadHmacPad(
    schedule: written,
    key: key,
    pad: pad,
    word: exactAdd(left: word, right: 1),
  )
}

function hmacKeyByte(key: PreparedHmacKey, at: Int): Int {
  return match key {
    ShortHmacKey(value) => if (at < bytes.length(of: value)) {
      produce byteAt(input: value, at: at)
    } else {
      produce 0
    },
    HashedHmacKey(words) => if (at < 32) {
      produce sha256Byte(state: words, at: at)
    } else {
      produce 0
    },
  }
}

function compressDigestAfterPrefix(
  schedule: =WordSchedule,
  digest: Sha256State,
  state: Sha256State,
): =ScheduledSha256 {
  let =loaded = loadDigestBlock(schedule: schedule, digest: digest, word: 0)
  let =extended = extendSha256(schedule: loaded, word: 16)
  let =initialized = initializeSha256Working(
    schedule: extended,
    state: state,
    word: 0,
  )
  return sha256Rounds(schedule: initialized, round: 0, state: state)
}

function loadDigestBlock(
  schedule: =WordSchedule,
  digest: Sha256State,
  word: Int,
): =WordSchedule {
  if (word == 16) {
    return schedule
  }
  let value = if (word < 8) {
    produce sha256Word(state: digest, at: word)
  } else if (word == 8) {
    produce wordFromInt(value: 0x80000000)
  } else if (word == 15) {
    // (64-byte HMAC prefix + 32-byte digest) * 8 bits.
    produce wordFromInt(value: 768)
  } else {
    produce wordFromInt(value: 0)
  }
  let =written = putScheduleWord(schedule: schedule, index: word, value: value)
  return loadDigestBlock(
    schedule: written,
    digest: digest,
    word: exactAdd(left: word, right: 1),
  )
}

function derivePbkdfBlocks(
  schedule: =WordSchedule,
  key: PreparedHmacKey,
  salt: Bytes,
  iterations: Int,
  keyLength: Int,
  block: Int,
  produced: Int,
  reversed: List<Bytes>,
): =PbkdfResult {
  if (produced == keyLength) {
    return PbkdfResult(
      schedule: schedule,
      bytes: bytes.concatAll(chunks: reverseBytes(of: reversed, acc: [])),
    )
  }
  let message = bytes.concat(
    left: salt,
    right: bytes.fromIntList(of: [
      integerByte(value: block, fromRight: 3),
      integerByte(value: block, fromRight: 2),
      integerByte(value: block, fromRight: 1),
      integerByte(value: block, fromRight: 0),
    ]),
  )
  let ScheduledSha256(=afterFirst, first) = hmacBytesWithSchedule(
    schedule: schedule,
    key: key,
    data: message,
  )
  let ScheduledSha256(=afterRounds, accumulated) = pbkdfRounds(
    schedule: afterFirst,
    key: key,
    round: 1,
    iterations: iterations,
    previous: first,
    accumulated: first,
  )
  let available = exactSub(left: keyLength, right: produced)
  let count = if (available < 32) { produce available } else { produce 32 }
  let chunk = bytes.slice(of: sha256Bytes(state: accumulated), from: 0, to: count)
  return derivePbkdfBlocks(
    schedule: afterRounds,
    key: key,
    salt: salt,
    iterations: iterations,
    keyLength: keyLength,
    block: exactAdd(left: block, right: 1),
    produced: exactAdd(left: produced, right: count),
    reversed: list.prepend(item: chunk, onto: reversed),
  )
}

function pbkdfRounds(
  schedule: =WordSchedule,
  key: PreparedHmacKey,
  round: Int,
  iterations: Int,
  previous: Sha256State,
  accumulated: Sha256State,
): =ScheduledSha256 {
  if (round == iterations) {
    return ScheduledSha256(schedule: schedule, state: accumulated)
  }
  let ScheduledSha256(=nextSchedule, next) = hmacWordsWithSchedule(
    schedule: schedule,
    key: key,
    data: previous,
  )
  return pbkdfRounds(
    schedule: nextSchedule,
    key: key,
    round: exactAdd(left: round, right: 1),
    iterations: iterations,
    previous: next,
    accumulated: xorSha256(left: accumulated, right: next),
  )
}

function xorSha256(left: Sha256State, right: Sha256State): Sha256State {
  return Sha256State(
    a: xor(left: left.a, right: right.a),
    b: xor(left: left.b, right: right.b),
    c: xor(left: left.c, right: right.c),
    d: xor(left: left.d, right: right.d),
    e: xor(left: left.e, right: right.e),
    f: xor(left: left.f, right: right.f),
    g: xor(left: left.g, right: right.g),
    h: xor(left: left.h, right: right.h),
  )
}

function sha1Bytes(state: Sha1State): Bytes {
  return bytes.fromIntList(of: [
    wordByte(word: state.a, fromRight: 3), wordByte(word: state.a, fromRight: 2),
    wordByte(word: state.a, fromRight: 1), wordByte(word: state.a, fromRight: 0),
    wordByte(word: state.b, fromRight: 3), wordByte(word: state.b, fromRight: 2),
    wordByte(word: state.b, fromRight: 1), wordByte(word: state.b, fromRight: 0),
    wordByte(word: state.c, fromRight: 3), wordByte(word: state.c, fromRight: 2),
    wordByte(word: state.c, fromRight: 1), wordByte(word: state.c, fromRight: 0),
    wordByte(word: state.d, fromRight: 3), wordByte(word: state.d, fromRight: 2),
    wordByte(word: state.d, fromRight: 1), wordByte(word: state.d, fromRight: 0),
    wordByte(word: state.e, fromRight: 3), wordByte(word: state.e, fromRight: 2),
    wordByte(word: state.e, fromRight: 1), wordByte(word: state.e, fromRight: 0),
  ])
}

function sha256Bytes(state: Sha256State): Bytes {
  return bytes.fromIntList(of: [
    sha256Byte(state: state, at: 0), sha256Byte(state: state, at: 1),
    sha256Byte(state: state, at: 2), sha256Byte(state: state, at: 3),
    sha256Byte(state: state, at: 4), sha256Byte(state: state, at: 5),
    sha256Byte(state: state, at: 6), sha256Byte(state: state, at: 7),
    sha256Byte(state: state, at: 8), sha256Byte(state: state, at: 9),
    sha256Byte(state: state, at: 10), sha256Byte(state: state, at: 11),
    sha256Byte(state: state, at: 12), sha256Byte(state: state, at: 13),
    sha256Byte(state: state, at: 14), sha256Byte(state: state, at: 15),
    sha256Byte(state: state, at: 16), sha256Byte(state: state, at: 17),
    sha256Byte(state: state, at: 18), sha256Byte(state: state, at: 19),
    sha256Byte(state: state, at: 20), sha256Byte(state: state, at: 21),
    sha256Byte(state: state, at: 22), sha256Byte(state: state, at: 23),
    sha256Byte(state: state, at: 24), sha256Byte(state: state, at: 25),
    sha256Byte(state: state, at: 26), sha256Byte(state: state, at: 27),
    sha256Byte(state: state, at: 28), sha256Byte(state: state, at: 29),
    sha256Byte(state: state, at: 30), sha256Byte(state: state, at: 31),
  ])
}

function sha256Byte(state: Sha256State, at: Int): Int {
  return wordByte(
    word: sha256Word(state: state, at: quotient(value: at, divisor: 4)),
    fromRight: exactSub(left: 3, right: modulo(value: at, divisor: 4)),
  )
}

function sha256Word(state: Sha256State, at: Int): U32 {
  return match at {
    0 => state.a, 1 => state.b, 2 => state.c, 3 => state.d,
    4 => state.e, 5 => state.f, 6 => state.g, _ => state.h,
  }
}

function sha256Constant(round: Int): Int {
  return match round {
    0 => 0x428a2f98, 1 => 0x71374491, 2 => 0xb5c0fbcf, 3 => 0xe9b5dba5,
    4 => 0x3956c25b, 5 => 0x59f111f1, 6 => 0x923f82a4, 7 => 0xab1c5ed5,
    8 => 0xd807aa98, 9 => 0x12835b01, 10 => 0x243185be, 11 => 0x550c7dc3,
    12 => 0x72be5d74, 13 => 0x80deb1fe, 14 => 0x9bdc06a7, 15 => 0xc19bf174,
    16 => 0xe49b69c1, 17 => 0xefbe4786, 18 => 0x0fc19dc6, 19 => 0x240ca1cc,
    20 => 0x2de92c6f, 21 => 0x4a7484aa, 22 => 0x5cb0a9dc, 23 => 0x76f988da,
    24 => 0x983e5152, 25 => 0xa831c66d, 26 => 0xb00327c8, 27 => 0xbf597fc7,
    28 => 0xc6e00bf3, 29 => 0xd5a79147, 30 => 0x06ca6351, 31 => 0x14292967,
    32 => 0x27b70a85, 33 => 0x2e1b2138, 34 => 0x4d2c6dfc, 35 => 0x53380d13,
    36 => 0x650a7354, 37 => 0x766a0abb, 38 => 0x81c2c92e, 39 => 0x92722c85,
    40 => 0xa2bfe8a1, 41 => 0xa81a664b, 42 => 0xc24b8b70, 43 => 0xc76c51a3,
    44 => 0xd192e819, 45 => 0xd6990624, 46 => 0xf40e3585, 47 => 0x106aa070,
    48 => 0x19a4c116, 49 => 0x1e376c08, 50 => 0x2748774c, 51 => 0x34b0bcb5,
    52 => 0x391c0cb3, 53 => 0x4ed8aa4a, 54 => 0x5b9cca4f, 55 => 0x682e6ff3,
    56 => 0x748f82ee, 57 => 0x78a5636f, 58 => 0x84c87814, 59 => 0x8cc70208,
    60 => 0x90befffa, 61 => 0xa4506ceb, 62 => 0xbef9a3f7, _ => 0xc67178f2,
  }
}

function paddedLength(dataLength: Int, prefixLength: Int): Int {
  let required = exactAdd(
    left: exactAdd(left: prefixLength, right: dataLength),
    right: 9,
  )
  return exactMul(
    left: quotient(value: exactAdd(left: required, right: 63), divisor: 64),
    right: 64,
  )
}

function wordFromBytes(first: Int, second: Int, third: Int, fourth: Int): U32 {
  return wordFromInt(value: exactAdd(
    left: exactAdd(
      left: exactAdd(
        left: exactMul(left: first, right: 16777216),
        right: exactMul(left: second, right: 65536),
      ),
      right: exactMul(left: third, right: 256),
    ),
    right: fourth,
  ))
}

function wordFromInt(value: Int): U32 {
  return match u32.fromInt(of: value) {
    Ok(word) => word,
    Err(_) => panic("crypto hash word outside U32 range"),
  }
}

function putScheduleWord(
  schedule: =WordSchedule,
  index: Int,
  value: U32,
): =WordSchedule {
  setScheduleWord(
    of: *schedule,
    index: index,
    value: HostWord(value: u32.toInt(of: value)),
  )
  return schedule
}

function hostWord(of: U32): HostWord {
  return HostWord(value: u32.toInt(of: of))
}

function addWrap(left: U32, right: U32): U32 {
  return u32.wrappingAdd(left: left, right: right)
}

function and(left: U32, right: U32): U32 {
  return u32.bitAnd(left: left, right: right)
}

function xor(left: U32, right: U32): U32 {
  return u32.bitXor(left: left, right: right)
}

function not(of: U32): U32 {
  return u32.bitNot(of: of)
}

function xorByte(left: Int, right: Int): Int {
  return u32.toInt(of: xor(left: wordFromInt(value: left), right: wordFromInt(value: right)))
}

function wordByte(word: U32, fromRight: Int): Int {
  return u32.toInt(of: and(
    left: u32.logicalShiftRight(of: word, by: exactMul(left: fromRight, right: 8)),
    right: wordFromInt(value: 255),
  ))
}

function integerByte(value: Int, fromRight: Int): Int {
  if (fromRight > 5) {
    // Uno bounds all current hash inputs below 2^40 bits, so the upper two
    // bytes of the standard 64-bit length field are explicitly zero.
    return 0
  }
  let divisor = match fromRight {
    0 => 1, 1 => 256, 2 => 65536, 3 => 16777216,
    4 => 4294967296, _ => 1099511627776,
  }
  return modulo(value: quotient(value: value, divisor: divisor), divisor: 256)
}

function byteAt(input: Bytes, at: Int): Int {
  return match bytes.readU8(of: input, at: at) {
    Ok(value) => value,
    Err(_) => panic("crypto hash byte index invariant"),
  }
}

function reverseBytes(of: List<Bytes>, acc: List<Bytes>): List<Bytes> {
  return match of {
    [] => acc,
    [head, ...tail] => reverseBytes(of: tail, acc: list.prepend(item: head, onto: acc)),
  }
}

function exactAdd(left: Int, right: Int): Int {
  return match left + right { Ok(value) => value, Err(_) => panic("crypto hash addition overflow") }
}

function exactSub(left: Int, right: Int): Int {
  return match left - right { Ok(value) => value, Err(_) => panic("crypto hash subtraction overflow") }
}

function exactMul(left: Int, right: Int): Int {
  return match left * right { Ok(value) => value, Err(_) => panic("crypto hash multiplication overflow") }
}

function quotient(value: Int, divisor: Int): Int {
  return match value / divisor { Ok(result) => result, Err(_) => panic("crypto hash division invariant") }
}

function modulo(value: Int, divisor: Int): Int {
  return match value % divisor { Ok(result) => result, Err(_) => panic("crypto hash modulo invariant") }
}
