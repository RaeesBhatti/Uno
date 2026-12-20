// uno:crypto — portable cryptographic kernels for web and POSIX targets.
// Algorithms and bounds are one typed contract; target runtimes only provide
// the constant-time/native byte kernels.

import "uno:bytes"
import "uno:bounded_text" as boundedText
import { type Bytes } from "uno:bytes"
import {
  type =BoundedBuilder,
  type BoundedTextError,
} from "uno:bounded_text"
import "uno:list" as list
import "uno:log" as log
import "uno:managed_storage" as managedStorage
import {
  type =Reservation,
  type =Storage,
  NullStorage,
  PresentStorage,
} from "uno:managed_storage"
import "uno:string"
import "uno:u32" as u32
import "file:./crypto_provider.uno" as provider
import {
  type =DigestStream,
  type =GcmStream,
  type ProviderError,
  GcmStreamChunk,
  GcmStreamFailed,
  StreamHmacSha256,
  StreamSha1,
  StreamSha256,
} from "file:./crypto_provider.uno"

export type CryptoError = CryptoError(message: String)

export type SecureComparison = Same | Different

/// Fixed-size AES-256 key material. The constructor is private so an invalid
/// key cannot cross the runtime boundary.
export type Aes256GcmKey = Aes256GcmKey(private value: Bytes)

/// The 96-bit nonce form recommended for GCM. Nonce uniqueness remains the
/// caller's protocol invariant; `randomGcmNonce` is the safe default.
export type GcmNonce = GcmNonce(private value: Bytes)

/// Ciphertext with its trailing 128-bit authentication tag. It can only be
/// obtained from `seal` or a length-checked wire decoder.
export type Aes256GcmSealed = Aes256GcmSealed(private value: Bytes)

/// Public-key algorithms whose wire encodings Uno verifies directly.
export type SignatureAlgorithm =
  | Ed25519
  | EcdsaP256Sha256

extern "<stdlib.h>" for posix {
  type "size_t" as HostSize(value: Int)
  function "malloc" as hostAllocate(capacity: HostSize): =Storage
  function "free" as hostRelease(storage: =Storage): void
  function "arc4random_buf" as hostRandom(
    storage: *Storage,
    count: HostSize,
  ): void
}

extern "<string.h>" for posix {
  type "int" as FillByte(value: Int)
  type "void *" as StorageObservation
  function "memset" as hostFill(
    destination: *Storage,
    value: FillByte,
    count: HostSize,
  ): StorageObservation

}

extern "rt:compiler/bytes" {
  function constantTimeEqual as rawConstantTimeEqual(left: Bytes, right: Bytes): Bool
}

type =EncodeBuilder = EncodeBuilder(private inner: =BoundedBuilder)

function builderCreate(maxBytes: Int): =EncodeBuilder {
  return EncodeBuilder(inner: boundedText.create(maxBytes: maxBytes))
}

function builderAppendByte(
  builder: =EncodeBuilder,
  byte: Int,
): Result<=EncodeBuilder, BoundedTextError> {
  let EncodeBuilder(=inner) = builder
  return match boundedText.appendByte(builder: inner, byte: byte) {
    Ok(=next) => Ok(EncodeBuilder(inner: next)),
    Err(error) => Err(error),
  }
}

function builderFinish(builder: =EncodeBuilder): String {
  let EncodeBuilder(=inner) = builder
  return boundedText.finish(builder: inner)
}

extern "./crypto_shim.mjs" for web implements {
  sha1 as rawSha1
  sha1Sync as rawSha1Sync
  sha256 as rawSha256
  sha256Sync as rawSha256Sync
  hmacSha256 as rawHmacSha256
  hmacSha256Sync as rawHmacSha256Sync
  pbkdf2Sha256 as rawPbkdf2Sha256
  randomBytes as rawRandomBytes
  encodeBase64 as rawEncodeBase64
  decodeBase64 as rawDecodeBase64
  xor as rawXor
  secureCompare as secureCompare
  verifySignature as rawVerifySignature
  verifySignatureSync as rawVerifySignatureSync
  aes256GcmSeal as rawAes256GcmSeal
  aes256GcmSealSync as rawAes256GcmSealSync
  aes256GcmOpen as rawAes256GcmOpen
  aes256GcmOpenSync as rawAes256GcmOpenSync
  startDigestStream as rawDigestStart
  updateDigestStream as rawDigestUpdate
  finishDigestStream as rawDigestFinish
  abortDigestStream as rawDigestAbort
  startGcmStream as rawGcmStart
  updateGcmStream as rawGcmUpdate
  sealFinishGcmStream as rawGcmSealFinish
  openFinishGcmStream as rawGcmOpenFinish
  abortGcmStream as rawGcmAbort
}

async function rawVerifySignature(
  algorithm: String,
  subjectPublicKeyInfo: Bytes,
  message: Bytes,
  signature: Bytes,
): AsyncResult<Bool, CryptoError> {
  return provider.verifySignature(
    algorithm: algorithm,
    subjectPublicKeyInfo: subjectPublicKeyInfo,
    message: message,
    signature: signature,
  ) |> providerBoolResult
}

function rawVerifySignatureSync(
  algorithm: String,
  subjectPublicKeyInfo: Bytes,
  message: Bytes,
  signature: Bytes,
): Result<Bool, CryptoError> {
  return provider.verifySignature(
    algorithm: algorithm,
    subjectPublicKeyInfo: subjectPublicKeyInfo,
    message: message,
    signature: signature,
  ) |> providerBoolResult
}

async function rawAes256GcmSeal(
  key: Bytes,
  nonce: Bytes,
  plaintext: Bytes,
  associatedData: Bytes,
): AsyncResult<Bytes, CryptoError> {
  return provider.aes256GcmSeal(
    key: key,
    nonce: nonce,
    plaintext: plaintext,
    associatedData: associatedData,
  ) |> providerBytesResult
}

function rawAes256GcmSealSync(
  key: Bytes,
  nonce: Bytes,
  plaintext: Bytes,
  associatedData: Bytes,
): Result<Bytes, CryptoError> {
  return provider.aes256GcmSeal(
    key: key,
    nonce: nonce,
    plaintext: plaintext,
    associatedData: associatedData,
  ) |> providerBytesResult
}

async function rawAes256GcmOpen(
  key: Bytes,
  nonce: Bytes,
  sealed: Bytes,
  associatedData: Bytes,
): AsyncResult<Bytes, CryptoError> {
  return provider.aes256GcmOpen(
    key: key,
    nonce: nonce,
    sealed: sealed,
    associatedData: associatedData,
  ) |> providerBytesResult
}

function rawAes256GcmOpenSync(
  key: Bytes,
  nonce: Bytes,
  sealed: Bytes,
  associatedData: Bytes,
): Result<Bytes, CryptoError> {
  return provider.aes256GcmOpen(
    key: key,
    nonce: nonce,
    sealed: sealed,
    associatedData: associatedData,
  ) |> providerBytesResult
}

// Native OpenSSL streams. Every use of the provider namespace stays inside
// these replaced bodies, so web builds never reach the POSIX provider.
type DigestAlgorithm =
  | Sha1Algorithm
  | Sha256Algorithm
  | HmacSha256Algorithm(key: Bytes)

type =NativeGcmStep =
  | NativeGcmChunk(stream: =GcmStream, output: Bytes)
  | NativeGcmFailed(error: CryptoError)

function rawDigestStart(algorithm: DigestAlgorithm): Result<=DigestStream, CryptoError> {
  return match provider.startDigestStream(kind: match algorithm {
    Sha1Algorithm => StreamSha1,
    Sha256Algorithm => StreamSha256,
    HmacSha256Algorithm(key) => StreamHmacSha256(key: key),
  }) {
    Ok(=stream) => Ok(stream),
    Err(error) => Err(CryptoError(message: error.message)),
  }
}

function rawDigestUpdate(stream: =DigestStream, chunk: Bytes): Result<=DigestStream, CryptoError> {
  return match provider.updateDigestStream(stream: stream, chunk: chunk) {
    Ok(=next) => Ok(next),
    Err(error) => Err(CryptoError(message: error.message)),
  }
}

function rawDigestFinish(stream: =DigestStream): Result<Bytes, CryptoError> {
  return provider.finishDigestStream(stream: stream) |> providerBytesResult
}

function rawDigestAbort(stream: =DigestStream): void {
  return provider.abortDigestStream(stream: stream)
}

function rawGcmStart(
  decrypting: Bool,
  key: Bytes,
  nonce: Bytes,
  associatedData: Bytes,
): Result<=GcmStream, CryptoError> {
  return match provider.startGcmStream(
    decrypting: decrypting,
    key: key,
    nonce: nonce,
    associatedData: associatedData,
  ) {
    Ok(=stream) => Ok(stream),
    Err(error) => Err(CryptoError(message: error.message)),
  }
}

function rawGcmUpdate(stream: =GcmStream, chunk: Bytes): =NativeGcmStep {
  return match provider.updateGcmStream(stream: stream, chunk: chunk) {
    GcmStreamChunk(=next, output) => NativeGcmChunk(stream: next, output: output),
    GcmStreamFailed(error) => NativeGcmFailed(error: CryptoError(message: error.message)),
  }
}

function rawGcmSealFinish(stream: =GcmStream): Result<Bytes, CryptoError> {
  return provider.sealFinishGcmStream(stream: stream) |> providerBytesResult
}

function rawGcmOpenFinish(stream: =GcmStream, tag: Bytes): Result<Bytes, CryptoError> {
  return provider.openFinishGcmStream(stream: stream, tag: tag) |> providerBytesResult
}

function rawGcmAbort(stream: =GcmStream): void {
  return provider.abortGcmStream(stream: stream)
}

function providerBytesResult(
  result: Result<Bytes, ProviderError>,
): Result<Bytes, CryptoError> {
  return match result {
    Ok(value) => Ok(value),
    Err(error) => Err(CryptoError(message: error.message)),
  }
}

function providerBoolResult(
  result: Result<Bool, ProviderError>,
): Result<Bool, CryptoError> {
  return match result {
    Ok(value) => Ok(value),
    Err(error) => Err(CryptoError(message: error.message)),
  }
}

// OpenSSL computes the same digest as the portable kernels; the portable
// kernels remain the result on hosts without a usable libcrypto 3, so hashing
// never becomes unavailable (unlike PBKDF2, which has no bounded portable cost).
async function rawSha1(of: Bytes): AsyncResult<Bytes, CryptoError> {
  return rawSha1Sync(of)
}

function rawSha1Sync(of: Bytes): Result<Bytes, CryptoError> {
  return match provider.sha1(of: of) {
    Ok(digest) => Ok(digest),
    Err(_) => Ok(portableSha1(of: of)),
  }
}

async function rawSha256(of: Bytes): AsyncResult<Bytes, CryptoError> {
  return rawSha256Sync(of)
}

function rawSha256Sync(of: Bytes): Result<Bytes, CryptoError> {
  return match provider.sha256(of: of) {
    Ok(digest) => Ok(digest),
    Err(_) => Ok(portableSha256(of: of)),
  }
}

async function rawHmacSha256(
  key: Bytes,
  data: Bytes,
): AsyncResult<Bytes, CryptoError> {
  return rawHmacSha256Sync(key, data)
}

function rawHmacSha256Sync(
  key: Bytes,
  data: Bytes,
): Result<Bytes, CryptoError> {
  return match provider.hmacSha256(key: key, data: data) {
    Ok(digest) => Ok(digest),
    Err(_) => Ok(portableHmacSha256(key: key, data: data)),
  }
}

async function rawPbkdf2Sha256(
  password: Bytes,
  salt: Bytes,
  iterations: Int,
  keyLength: Int,
): AsyncResult<Bytes, CryptoError> {
  return provider.pbkdf2Sha256(
    password: password,
    salt: salt,
    iterations: iterations,
    keyLength: keyLength,
  ) |> providerBytesResult
}

type =RandomBuffer = RandomBuffer(
  storage: =Storage,
  reservation: =Reservation,
  count: Int,
  allocated: Int,
)

function rawRandomBytes(count: Int): Result<Bytes, CryptoError> {
  if (count < 0 || count > 67108864) {
    return Err(CryptoError(
      message: "crypto.randomBytes: count must be between 0 and 67108864",
    ))
  }
  if (count == 0) {
    return Ok(bytes.empty)
  }
  let allocated = exactAdd(left: count, right: 1)
  let =reservation = managedStorage.reserve(bytes: allocated)
  let =allocation = hostAllocate(capacity: HostSize(value: allocated))
  return match managedStorage.observe(storage: allocation) {
    NullStorage(=missing) => {
      hostRelease(storage: missing)
      managedStorage.release(reservation: reservation)
      produce Err(CryptoError(message: "crypto.randomBytes: out of memory"))
    },
    PresentStorage(=storage) => {
      let =buffer = RandomBuffer(
        storage: storage,
        reservation: reservation,
        count: count,
        allocated: allocated,
      )
      let RandomBuffer(=ownedStorage, =ownedReservation, initialized, capacity) = buffer
      if (initialized < 0 || initialized >= capacity) {
        hostRelease(storage: ownedStorage)
        managedStorage.release(reservation: ownedReservation)
        produce panic("crypto.randomBytes allocation invariant")
      } else {
        hostRandom(
          storage: *ownedStorage,
          count: HostSize(value: initialized),
        )
        hostFill(
          destination: *ownedStorage atBytes initialized,
          value: FillByte(value: 0),
          count: HostSize(value: 1),
        )
        produce Ok(bytes.adoptStorage(
          storage: ownedStorage,
          initializedBytes: initialized,
          reservation: ownedReservation,
        ))
      }
    },
  }
}

function rawEncodeBase64(of: Bytes): String {
  return concatEncodedChunks(chunks: list.reverse(of: encodeBase64Chunks(
    input: of,
    at: 0,
    length: bytes.length(of: of),
    reversed: [],
  )))
}

function encodeBase64Chunks(
  input: Bytes,
  at: Int,
  length: Int,
  reversed: List<String>,
): List<String> {
  if (at == length) {
    return reversed
  }
  // 3,072 input bytes encode to exactly 4,096 output bytes. Besides keeping
  // the builder small, this bounds the recursive linear-builder handoff to
  // 1,024 steps on backends that cannot turn that ownership transition into
  // a self-tail loop.
  let end = if (exactSub(left: length, right: at) > 3072) {
    produce exactAdd(left: at, right: 3072)
  } else {
    produce length
  }
  let outputBytes = exactMul(
    left: quotient(value: exactAdd(left: exactSub(left: end, right: at), right: 2), divisor: 3),
    right: 4,
  )
  let =builder = builderCreate(maxBytes: outputBytes)
  let encoded = encodeBase64Chunk(
    input: input,
    at: at,
    end: end,
    builder: builder,
  )
  return encodeBase64Chunks(
    input: input,
    at: end,
    length: length,
    reversed: list.prepend(item: encoded, onto: reversed),
  )
}

function encodeBase64Chunk(
  input: Bytes,
  at: Int,
  end: Int,
  builder: =EncodeBuilder,
): String {
  if (at == end) {
    return builderFinish(builder: builder)
  }
  let remaining = exactSub(left: end, right: at)
  let first = byteAt(input: input, at: at)
  let second = if (remaining > 1) {
    produce byteAt(input: input, at: exactAdd(left: at, right: 1))
  } else {
    produce 0
  }
  let third = if (remaining > 2) {
    produce byteAt(input: input, at: exactAdd(left: at, right: 2))
  } else {
    produce 0
  }
  let firstIndex = quotient(value: first, divisor: 4)
  let secondIndex = exactAdd(
    left: exactMul(left: modulo(value: first, divisor: 4), right: 16),
    right: quotient(value: second, divisor: 16),
  )
  let thirdIndex = exactAdd(
    left: exactMul(left: modulo(value: second, divisor: 16), right: 4),
    right: quotient(value: third, divisor: 64),
  )
  let fourthIndex = modulo(value: third, divisor: 64)
  let =afterFirst = appendEncodedByte(builder: builder, byte: base64Byte(index: firstIndex))
  let =afterSecond = appendEncodedByte(builder: afterFirst, byte: base64Byte(index: secondIndex))
  let =afterThird = appendEncodedByte(
    builder: afterSecond,
    byte: if (remaining > 1) { produce base64Byte(index: thirdIndex) } else { produce 61 },
  )
  let =afterFourth = appendEncodedByte(
    builder: afterThird,
    byte: if (remaining > 2) { produce base64Byte(index: fourthIndex) } else { produce 61 },
  )
  return encodeBase64Chunk(
    input: input,
    at: exactAdd(left: at, right: if (remaining > 2) { produce 3 } else { produce remaining }),
    end: end,
    builder: afterFourth,
  )
}

function appendEncodedByte(builder: =EncodeBuilder, byte: Int): =EncodeBuilder {
  return match builderAppendByte(builder: builder, byte: byte) {
    Ok(=next) => next,
    Err(_) => panic("crypto Base64 output length invariant"),
  }
}

function concatEncodedChunks(chunks: List<String>): String {
  return match chunks {
    [] => "",
    [only] => only,
    _ => concatEncodedChunks(chunks: mergeEncodedPairs(
      chunks: chunks,
      reversed: [],
    )),
  }
}

function mergeEncodedPairs(
  chunks: List<String>,
  reversed: List<String>,
): List<String> {
  return match chunks {
    [] => list.reverse(of: reversed),
    [only] => list.reverse(of: list.prepend(item: only, onto: reversed)),
    [left, right, ...rest] => mergeEncodedPairs(
      chunks: rest,
      reversed: list.prepend(item: left + right, onto: reversed),
    ),
  }
}

function rawDecodeBase64(of: String): Result<Bytes, CryptoError> {
  let length = string.length(of: of)
  if (modulo(value: length, divisor: 4) != 0) {
    return Err(CryptoError(message: "crypto.decodeBase64: invalid length"))
  }
  return decodeBase64Chunks(
    input: of,
    at: 0,
    length: length,
    reversedChunks: [],
  )
}

function decodeBase64Chunks(
  input: String,
  at: Int,
  length: Int,
  reversedChunks: List<Bytes>,
): Result<Bytes, CryptoError> {
  if (at == length) {
    return Ok(bytes.concatAll(chunks: list.reverse(of: reversedChunks)))
  }
  // 4,096 encoded bytes contain exactly 1,024 quartets, bounding recursion
  // even on backends that do not optimize Result-returning self calls.
  let end = if (exactSub(left: length, right: at) > 4096) {
    produce exactAdd(left: at, right: 4096)
  } else {
    produce length
  }
  let chunk = try decodeBase64Chunk(
    input: input,
    at: at,
    end: end,
    length: length,
    reversed: [],
  )
  return decodeBase64Chunks(
    input: input,
    at: end,
    length: length,
    reversedChunks: list.prepend(item: chunk, onto: reversedChunks),
  )
}

function decodeBase64Chunk(
  input: String,
  at: Int,
  end: Int,
  length: Int,
  reversed: List<Int>,
): Result<Bytes, CryptoError> {
  if (at == end) {
    return Ok(bytes.fromIntList(of: list.reverse(of: reversed)))
  }
  let final = exactAdd(left: at, right: 4) == length
  let a = base64Value(input: input, at: at)
  let b = base64Value(input: input, at: exactAdd(left: at, right: 1))
  let cCharacter = string.slice(
    of: input,
    from: exactAdd(left: at, right: 2),
    to: exactAdd(left: at, right: 3),
  )
  let dCharacter = string.slice(
    of: input,
    from: exactAdd(left: at, right: 3),
    to: exactAdd(left: at, right: 4),
  )
  let c = if (cCharacter == "=") { produce 0 } else {
    produce base64Value(input: input, at: exactAdd(left: at, right: 2))
  }
  let d = if (dCharacter == "=") { produce 0 } else {
    produce base64Value(input: input, at: exactAdd(left: at, right: 3))
  }
  let paddingValid = if (!final) {
    produce cCharacter != "=" && dCharacter != "="
  } else {
    produce !(cCharacter == "=" && dCharacter != "=")
  }
  if (a < 0 || b < 0 || c < 0 || d < 0 || !paddingValid) {
    return Err(CryptoError(message: "crypto.decodeBase64: invalid character or padding"))
  }
  let first = exactAdd(left: exactMul(left: a, right: 4), right: quotient(value: b, divisor: 16))
  let second = exactAdd(
    left: exactMul(left: modulo(value: b, divisor: 16), right: 16),
    right: quotient(value: c, divisor: 4),
  )
  let third = exactAdd(left: exactMul(left: modulo(value: c, divisor: 4), right: 64), right: d)
  let withFirst = list.prepend(item: first, onto: reversed)
  let withSecond = if (cCharacter == "=") {
    produce withFirst
  } else {
    produce list.prepend(item: second, onto: withFirst)
  }
  let withThird = if (dCharacter == "=") {
    produce withSecond
  } else {
    produce list.prepend(item: third, onto: withSecond)
  }
  return decodeBase64Chunk(
    input: input,
    at: exactAdd(left: at, right: 4),
    end: end,
    length: length,
    reversed: withThird,
  )
}

function rawXor(left: Bytes, right: Bytes): Result<Bytes, CryptoError> {
  let length = bytes.length(of: left)
  if (length != bytes.length(of: right)) {
    return Err(CryptoError(message: "crypto.xor: lengths differ"))
  }
  return Ok(bytes.fromIntList(of: list.reverse(of: xorFrom(
    left: left,
    right: right,
    at: 0,
    length: length,
    reversed: [],
  ))))
}

function xorFrom(
  left: Bytes,
  right: Bytes,
  at: Int,
  length: Int,
  reversed: List<Int>,
): List<Int> {
  if (at == length) {
    return reversed
  }
  return xorFrom(
    left: left,
    right: right,
    at: exactAdd(left: at, right: 1),
    length: length,
    reversed: list.prepend(
      item: xorByte(
        left: byteAt(input: left, at: at),
        right: byteAt(input: right, at: at),
        bit: 1,
        value: 0,
      ),
      onto: reversed,
    ),
  )
}

function base64Byte(index: Int): Int {
  return if (index < 26) {
    produce exactAdd(left: 65, right: index)
  } else if (index < 52) {
    produce exactAdd(left: 97, right: exactSub(left: index, right: 26))
  } else if (index < 62) {
    produce exactAdd(left: 48, right: exactSub(left: index, right: 52))
  } else if (index == 62) {
    produce 43
  } else {
    produce 47
  }
}

function base64Value(input: String, at: Int): Int {
  let byte = string.firstUtf8Byte(of: string.slice(
    of: input,
    from: at,
    to: exactAdd(left: at, right: 1),
  ))
  return if (byte >= 65 && byte <= 90) {
    produce exactSub(left: byte, right: 65)
  } else if (byte >= 97 && byte <= 122) {
    produce exactAdd(left: exactSub(left: byte, right: 97), right: 26)
  } else if (byte >= 48 && byte <= 57) {
    produce exactAdd(left: exactSub(left: byte, right: 48), right: 52)
  } else if (byte == 43) {
    produce 62
  } else if (byte == 47) {
    produce 63
  } else {
    produce -1
  }
}

function byteAt(input: Bytes, at: Int): Int {
  return match bytes.readU8(of: input, at: at) {
    Ok(value) => value,
    Err(_) => panic("crypto byte index invariant"),
  }
}

function xorByte(left: Int, right: Int, bit: Int, value: Int): Int {
  if (bit > 128) {
    return value
  }
  let leftSet = modulo(value: quotient(value: left, divisor: bit), divisor: 2)
  let rightSet = modulo(value: quotient(value: right, divisor: bit), divisor: 2)
  return xorByte(
    left: left,
    right: right,
    bit: exactMul(left: bit, right: 2),
    value: if (leftSet != rightSet) { produce exactAdd(left: value, right: bit) } else { produce value },
  )
}

function exactAdd(left: Int, right: Int): Int {
  return match left + right | Ok(value) => value | Err(_) => panic("crypto addition overflow")
}

function exactSub(left: Int, right: Int): Int {
  return match left - right | Ok(value) => value | Err(_) => panic("crypto subtraction overflow")
}

function exactMul(left: Int, right: Int): Int {
  return match left * right | Ok(value) => value | Err(_) => panic("crypto multiplication overflow")
}

function quotient(value: Int, divisor: Int): Int {
  return match value / divisor | Ok(result) => result | Err(_) => panic("crypto division invariant")
}

function modulo(value: Int, divisor: Int): Int {
  return match value % divisor | Ok(result) => result | Err(_) => panic("crypto modulo invariant")
}

export function aes256GcmKey(value: Bytes): Result<Aes256GcmKey, CryptoError> {
  return if (bytes.length(of: value) == 32) {
    produce Ok(Aes256GcmKey(value: value))
  } else {
    produce Err(CryptoError(message: "crypto.aes256GcmKey requires exactly 32 bytes"))
  }
}

export function gcmNonce(value: Bytes): Result<GcmNonce, CryptoError> {
  return if (bytes.length(of: value) == 12) {
    produce Ok(GcmNonce(value: value))
  } else {
    produce Err(CryptoError(message: "crypto.gcmNonce requires exactly 12 bytes"))
  }
}

export function gcmNonceBytes(nonce: GcmNonce): Bytes {
  let GcmNonce(value) = nonce
  return value
}

export function randomGcmNonce(unused: Int): Result<GcmNonce, CryptoError> {
  let checked = match unused + 0 | Ok(_) => unused | Err(_) => unused
  let value = try randomBytes(count: match checked + 12 | Ok(found) => found | Err(_) => 12)
  return gcmNonce(value: value)
}

export function aes256GcmSealed(value: Bytes): Result<Aes256GcmSealed, CryptoError> {
  return if (bytes.length(of: value) >= 16) {
    produce Ok(Aes256GcmSealed(value: value))
  } else {
    produce Err(CryptoError(message: "crypto.aes256GcmSealed requires a 16-byte authentication tag"))
  }
}

export function sealedBytes(sealed: Aes256GcmSealed): Bytes {
  let Aes256GcmSealed(value) = sealed
  return value
}

export async function aes256GcmSeal(
  key: Aes256GcmKey,
  nonce: GcmNonce,
  plaintext: Bytes,
  associatedData: Bytes,
): AsyncResult<Aes256GcmSealed, CryptoError> {
  let Aes256GcmKey(keyBytes) = key
  let GcmNonce(nonceBytes) = nonce
  if (bytes.length(of: plaintext) > 67108864
    || bytes.length(of: associatedData) > 67108864) {
    return Err(CryptoError(
      message: "crypto.aes256GcmSeal: plaintext and associatedData must each fit within 64 MiB",
    ))
  }
  let value = try await rawAes256GcmSeal(
    key: keyBytes,
    nonce: nonceBytes,
    plaintext: plaintext,
    associatedData: associatedData,
  )
  return aes256GcmSealed(value: value)
}

export function aes256GcmSealSync(
  key: Aes256GcmKey,
  nonce: GcmNonce,
  plaintext: Bytes,
  associatedData: Bytes,
): Result<Aes256GcmSealed, CryptoError> {
  let Aes256GcmKey(keyBytes) = key
  let GcmNonce(nonceBytes) = nonce
  if (bytes.length(of: plaintext) > 67108864
    || bytes.length(of: associatedData) > 67108864) {
    return Err(CryptoError(
      message: "crypto.aes256GcmSeal: plaintext and associatedData must each fit within 64 MiB",
    ))
  }
  let value = try rawAes256GcmSealSync(
    key: keyBytes,
    nonce: nonceBytes,
    plaintext: plaintext,
    associatedData: associatedData,
  )
  return aes256GcmSealed(value: value)
}

export async function aes256GcmOpen(
  key: Aes256GcmKey,
  nonce: GcmNonce,
  sealed: Aes256GcmSealed,
  associatedData: Bytes,
): AsyncResult<Bytes, CryptoError> {
  let Aes256GcmKey(keyBytes) = key
  let GcmNonce(nonceBytes) = nonce
  let Aes256GcmSealed(sealedBytes) = sealed
  if (bytes.length(of: sealedBytes) > 67108880
    || bytes.length(of: associatedData) > 67108864) {
    return Err(CryptoError(
      message: "crypto.aes256GcmOpen: sealed and associatedData exceed their 64 MiB bounds",
    ))
  }
  return await rawAes256GcmOpen(
    key: keyBytes,
    nonce: nonceBytes,
    sealed: sealedBytes,
    associatedData: associatedData,
  )
}

export function aes256GcmOpenSync(
  key: Aes256GcmKey,
  nonce: GcmNonce,
  sealed: Aes256GcmSealed,
  associatedData: Bytes,
): Result<Bytes, CryptoError> {
  let Aes256GcmKey(keyBytes) = key
  let GcmNonce(nonceBytes) = nonce
  let Aes256GcmSealed(sealedBytes) = sealed
  if (bytes.length(of: sealedBytes) > 67108880
    || bytes.length(of: associatedData) > 67108864) {
    return Err(CryptoError(
      message: "crypto.aes256GcmOpen: sealed and associatedData exceed their 64 MiB bounds",
    ))
  }
  return rawAes256GcmOpenSync(
    key: keyBytes,
    nonce: nonceBytes,
    sealed: sealedBytes,
    associatedData: associatedData,
  )
}

/// SHA-1 compatibility digest. This exists for protocols that mandate it
/// (notably the WebSocket opening handshake), not for security decisions.
export async function sha1(of: Bytes): AsyncResult<Bytes, CryptoError> {
  if (bytes.length(of: of) > 67108864) {
    return Err(CryptoError(message: "crypto.sha1: input exceeds 64 MiB"))
  }
  return await rawSha1(of)
}

/// Synchronous SHA-1 for small protocol handshakes that cannot suspend while
/// holding a linear transport. Prefer `sha1` for application-sized inputs.
/// The runtime applies the same 64 MiB input bound as every byte kernel.
export function sha1Sync(of: Bytes): Result<Bytes, CryptoError> {
  if (bytes.length(of: of) > 67108864) {
    return Err(CryptoError(message: "crypto.sha1Sync: input exceeds 64 MiB"))
  }
  return rawSha1Sync(of)
}

export async function sha256(of: Bytes): AsyncResult<Bytes, CryptoError> {
  if (bytes.length(of: of) > 67108864) {
    return Err(CryptoError(message: "crypto.sha256: input exceeds 64 MiB"))
  }
  return await rawSha256(of)
}

/// Synchronous SHA-256 for small protocol transcripts processed while a
/// linear transport is borrowed. The native runtime enforces the same 64 MiB
/// input bound as the asynchronous form.
export function sha256Sync(of: Bytes): Result<Bytes, CryptoError> {
  if (bytes.length(of: of) > 67108864) {
    return Err(CryptoError(message: "crypto.sha256Sync: input exceeds 64 MiB"))
  }
  return rawSha256Sync(of)
}

export async function hmacSha256(
  key: Bytes,
  data: Bytes,
): AsyncResult<Bytes, CryptoError> {
  if (bytes.length(of: key) > 67108864 || bytes.length(of: data) > 67108864) {
    return Err(CryptoError(message: "crypto.hmacSha256: key and data must each fit within 64 MiB"))
  }
  return await rawHmacSha256(key, data)
}

/// Synchronous HMAC for small native protocol cookies and handshakes.
export function hmacSha256Sync(
  key: Bytes,
  data: Bytes,
): Result<Bytes, CryptoError> {
  if (bytes.length(of: key) > 67108864 || bytes.length(of: data) > 67108864) {
    return Err(CryptoError(message: "crypto.hmacSha256Sync: key and data must each fit within 64 MiB"))
  }
  return rawHmacSha256Sync(key, data)
}

/// Incremental SHA-256. Uses an OpenSSL libcrypto 3 context when the host
/// provides one and the portable Uno kernel otherwise (including the web
/// target), so starting a hasher cannot fail. Unlike `sha256Sync`, neither a
/// chunk nor the whole stream is limited to 64 MiB.
///
/// A linear hasher must end in exactly one `sha256Finish` or `sha256Abort`,
/// which releases any native context.
export type =Sha256Hasher = Sha256Hasher(private state: =DigestState)

/// Incremental SHA-1 for protocols that mandate it; see `sha1`.
export type =Sha1Hasher = Sha1Hasher(private state: =DigestState)

/// Incremental HMAC-SHA-256 (RFC 2104) over a key of any length.
export type =HmacSha256 = HmacSha256(private state: =DigestState)

export function sha256Start(): =Sha256Hasher {
  return Sha256Hasher(state: startDigestState(algorithm: Sha256Algorithm))
}

export function sha256Update(hasher: =Sha256Hasher, chunk: Bytes): =Sha256Hasher {
  let Sha256Hasher(=state) = hasher
  return Sha256Hasher(state: updateDigestState(state: state, chunk: chunk))
}

/// The 32-byte digest. An earlier provider failure is reported here.
export function sha256Finish(hasher: =Sha256Hasher): Result<Bytes, CryptoError> {
  let Sha256Hasher(=state) = hasher
  return finishDigestState(state: state)
}

export function sha256Abort(hasher: =Sha256Hasher): void {
  let Sha256Hasher(=state) = hasher
  return abortDigestState(state: state)
}

export function sha1Start(): =Sha1Hasher {
  return Sha1Hasher(state: startDigestState(algorithm: Sha1Algorithm))
}

export function sha1Update(hasher: =Sha1Hasher, chunk: Bytes): =Sha1Hasher {
  let Sha1Hasher(=state) = hasher
  return Sha1Hasher(state: updateDigestState(state: state, chunk: chunk))
}

/// The 20-byte digest. An earlier provider failure is reported here.
export function sha1Finish(hasher: =Sha1Hasher): Result<Bytes, CryptoError> {
  let Sha1Hasher(=state) = hasher
  return finishDigestState(state: state)
}

export function sha1Abort(hasher: =Sha1Hasher): void {
  let Sha1Hasher(=state) = hasher
  return abortDigestState(state: state)
}

export function hmacSha256Start(key: Bytes): =HmacSha256 {
  return HmacSha256(state: startDigestState(algorithm: HmacSha256Algorithm(key: key)))
}

export function hmacSha256Update(mac: =HmacSha256, chunk: Bytes): =HmacSha256 {
  let HmacSha256(=state) = mac
  return HmacSha256(state: updateDigestState(state: state, chunk: chunk))
}

/// The 32-byte MAC. Compare it to an expected MAC with `secureCompare`.
export function hmacSha256Finish(mac: =HmacSha256): Result<Bytes, CryptoError> {
  let HmacSha256(=state) = mac
  return finishDigestState(state: state)
}

export function hmacSha256Abort(mac: =HmacSha256): void {
  let HmacSha256(=state) = mac
  return abortDigestState(state: state)
}

// A native update that fails has already released its context; the error is
// kept and returned by finish so updates stay infallible for callers.
type =DigestState =
  | NativeDigest(stream: =DigestStream)
  | PortableDigestState(digest: PortableDigest)
  | PortableHmacState(inner: PortableDigest, outer: Sha256State)
  | FailedDigest(error: CryptoError)

function startDigestState(algorithm: DigestAlgorithm): =DigestState {
  return match rawDigestStart(algorithm: algorithm) {
    Ok(=stream) => NativeDigest(stream: stream),
    Err(_) => match algorithm {
      Sha1Algorithm => PortableDigestState(digest: PortableDigest(
        words: Sha1Words(state: sha1InitialState),
        pending: bytes.empty,
        processed: 0,
      )),
      Sha256Algorithm => PortableDigestState(digest: PortableDigest(
        words: Sha256Words(state: sha256InitialState),
        pending: bytes.empty,
        processed: 0,
      )),
      HmacSha256Algorithm(key) => portableHmacStart(key: key),
    },
  }
}

function updateDigestState(state: =DigestState, chunk: Bytes): =DigestState {
  return match state {
    NativeDigest(=stream) => match rawDigestUpdate(stream: stream, chunk: chunk) {
      Ok(=next) => NativeDigest(stream: next),
      Err(error) => FailedDigest(error: error),
    },
    PortableDigestState(digest) => if (bytes.length(of: chunk) <= portableRemaining(digest: digest)) {
      produce PortableDigestState(digest: absorbPortable(digest: digest, chunk: chunk))
    } else {
      produce FailedDigest(error: portableLengthError)
    },
    PortableHmacState(inner, outer) => if (bytes.length(of: chunk) <= portableRemaining(digest: inner)) {
      produce PortableHmacState(inner: absorbPortable(digest: inner, chunk: chunk), outer: outer)
    } else {
      produce FailedDigest(error: portableLengthError)
    },
    FailedDigest(error) => FailedDigest(error: error),
  }
}

function finishDigestState(state: =DigestState): Result<Bytes, CryptoError> {
  return match state {
    NativeDigest(=stream) => rawDigestFinish(stream: stream),
    PortableDigestState(digest) => Ok(portableWordsBytes(words: finishPortable(digest: digest))),
    PortableHmacState(inner, outer) => Ok(portableHmacBytes(inner: inner, outer: outer)),
    FailedDigest(error) => Err(error),
  }
}

function abortDigestState(state: =DigestState): void {
  return match state {
    NativeDigest(=stream) => rawDigestAbort(stream: stream),
    PortableDigestState(_) => void,
    PortableHmacState(_, _) => void,
    FailedDigest(_) => void,
  }
}

/// Incremental AES-256-GCM encryption through OpenSSL libcrypto 3. The
/// running plaintext total is limited to 2^36 - 32 bytes per nonce (NIST SP
/// 800-38D) and each chunk to 64 MiB. Native hosts only: on the web target
/// and without libcrypto, `aes256GcmSealStart` returns a CryptoError.
///
/// A linear sealer ends in exactly one `aes256GcmSealFinish`,
/// `aes256GcmSealAbort`, or failed update.
export type =Aes256GcmSealer = Aes256GcmSealer(private stream: =GcmStream)

/// A failed step has already released the sealer.
export type =Aes256GcmSealStep =
  | Aes256GcmSealedChunk(sealer: =Aes256GcmSealer, ciphertext: Bytes)
  | Aes256GcmSealFailed(error: CryptoError)

/// Incremental AES-256-GCM decryption; see `Aes256GcmSealer` for bounds.
///
/// Plaintext chunks are released before the tag has been checked. Callers
/// must not act on, store, or forward any chunk as authentic until
/// `aes256GcmOpenFinish` returns `Ok`; on `Err`, discard every chunk.
export type =Aes256GcmOpener = Aes256GcmOpener(private stream: =GcmStream)

/// A failed step has already released the opener.
export type =Aes256GcmOpenStep =
  | Aes256GcmOpenedChunk(opener: =Aes256GcmOpener, plaintext: Bytes)
  | Aes256GcmOpenFailed(error: CryptoError)

/// Begin sealing. All associated data (at most 64 MiB) is authenticated here.
export function aes256GcmSealStart(
  key: Aes256GcmKey,
  nonce: GcmNonce,
  associatedData: Bytes,
): Result<=Aes256GcmSealer, CryptoError> {
  let Aes256GcmKey(keyBytes) = key
  let GcmNonce(nonceBytes) = nonce
  return match rawGcmStart(
    decrypting: false,
    key: keyBytes,
    nonce: nonceBytes,
    associatedData: associatedData,
  ) {
    Ok(=stream) => Ok(Aes256GcmSealer(stream: stream)),
    Err(error) => Err(error),
  }
}

/// Encrypt one chunk of at most 64 MiB; the ciphertext has the same length.
export function aes256GcmSealUpdate(
  sealer: =Aes256GcmSealer,
  chunk: Bytes,
): =Aes256GcmSealStep {
  let Aes256GcmSealer(=stream) = sealer
  return match rawGcmUpdate(stream: stream, chunk: chunk) {
    NativeGcmChunk(=next, output) => Aes256GcmSealedChunk(
      sealer: Aes256GcmSealer(stream: next),
      ciphertext: output,
    ),
    NativeGcmFailed(error) => Aes256GcmSealFailed(error: error),
  }
}

/// Complete sealing and return the 16-byte authentication tag. The sealed
/// form `ciphertext chunks || tag` is what `aes256GcmOpenSync` accepts.
export function aes256GcmSealFinish(sealer: =Aes256GcmSealer): Result<Bytes, CryptoError> {
  let Aes256GcmSealer(=stream) = sealer
  return rawGcmSealFinish(stream: stream)
}

export function aes256GcmSealAbort(sealer: =Aes256GcmSealer): void {
  let Aes256GcmSealer(=stream) = sealer
  return rawGcmAbort(stream: stream)
}

/// Begin opening. All associated data (at most 64 MiB) is authenticated here.
export function aes256GcmOpenStart(
  key: Aes256GcmKey,
  nonce: GcmNonce,
  associatedData: Bytes,
): Result<=Aes256GcmOpener, CryptoError> {
  let Aes256GcmKey(keyBytes) = key
  let GcmNonce(nonceBytes) = nonce
  return match rawGcmStart(
    decrypting: true,
    key: keyBytes,
    nonce: nonceBytes,
    associatedData: associatedData,
  ) {
    Ok(=stream) => Ok(Aes256GcmOpener(stream: stream)),
    Err(error) => Err(error),
  }
}

/// Decrypt one ciphertext chunk of at most 64 MiB. The returned plaintext is
/// UNAUTHENTICATED until `aes256GcmOpenFinish` succeeds.
export function aes256GcmOpenUpdate(
  opener: =Aes256GcmOpener,
  chunk: Bytes,
): =Aes256GcmOpenStep {
  let Aes256GcmOpener(=stream) = opener
  return match rawGcmUpdate(stream: stream, chunk: chunk) {
    NativeGcmChunk(=next, output) => Aes256GcmOpenedChunk(
      opener: Aes256GcmOpener(stream: next),
      plaintext: output,
    ),
    NativeGcmFailed(error) => Aes256GcmOpenFailed(error: error),
  }
}

/// Verify the exact 16-byte tag and release the opener. `Ok` carries any
/// final plaintext (always empty for GCM) and authenticates every chunk;
/// `Err` means the ciphertext, associated data, nonce, key, or tag was wrong.
export function aes256GcmOpenFinish(
  opener: =Aes256GcmOpener,
  tag: Bytes,
): Result<Bytes, CryptoError> {
  let Aes256GcmOpener(=stream) = opener
  return rawGcmOpenFinish(stream: stream, tag: tag)
}

export function aes256GcmOpenAbort(opener: =Aes256GcmOpener): void {
  let Aes256GcmOpener(=stream) = opener
  return rawGcmAbort(stream: stream)
}

/// PBKDF2-HMAC-SHA-256. The host boundary enforces 1…1,000,000 iterations and
/// a 1…1024-byte result so attacker-controlled work and allocation are bounded.
/// Native hosts require OpenSSL libcrypto 3; unavailable providers return a
/// CryptoError. The portable source kernel remains below (`portablePbkdf2Sha256`).
export async function pbkdf2Sha256(
  password: Bytes,
  salt: Bytes,
  iterations: Int,
  keyLength: Int,
): AsyncResult<Bytes, CryptoError> {
  if (iterations < 1 || iterations > 1000000) {
    return Err(pbkdf2ValidationError(
      message: "crypto.pbkdf2Sha256: iterations must be between 1 and 1000000",
    ))
  }
  if (keyLength < 1 || keyLength > 1024) {
    return Err(pbkdf2ValidationError(
      message: "crypto.pbkdf2Sha256: keyLength must be between 1 and 1024",
    ))
  }
  if (bytes.length(of: password) > 67108864 || bytes.length(of: salt) > 67108864) {
    return Err(pbkdf2ValidationError(
      message: "crypto.pbkdf2Sha256: password and salt must each fit within 64 MiB",
    ))
  }
  return await rawPbkdf2Sha256(password, salt, iterations, keyLength)
}

function pbkdf2ValidationError(message: String): CryptoError {
  log.error(message: message)
  return CryptoError(message: message)
}

/// Cryptographically secure random bytes, explicitly bounded to 64 MiB.
export function randomBytes(count: Int): Result<Bytes, CryptoError> {
  return rawRandomBytes(count)
}

export function encodeBase64(of: Bytes): String {
  return rawEncodeBase64(of)
}

export function decodeBase64(of: String): Result<Bytes, CryptoError> {
  return rawDecodeBase64(of)
}

/// RFC 4648 base64url without padding, the canonical form for compact
/// authenticated tokens. This is pure Uno over the shared base64 kernel so
/// POSIX and web targets cannot drift in their wire encoding.
export function encodeBase64UrlUnpadded(of: Bytes): String {
  return base64ToUrl(
    value: stripBase64Padding(value: encodeBase64(of: of)),
    at: 0,
    acc: "",
  )
}

/// Decode canonical unpadded RFC 4648 base64url. Padding and standard-base64
/// alphabet characters are rejected instead of accepting multiple textual
/// representations of the same authenticated bytes.
export function decodeBase64UrlUnpadded(of: String): Result<Bytes, CryptoError> {
  let length = string.length(of: of)
  if (base64UrlCharactersValid(value: of, at: 0) == 0) {
    return Err(CryptoError(message: "crypto.decodeBase64UrlUnpadded found an invalid character"))
  }
  let padding = try base64UrlPadding(length: length)
  return rawDecodeBase64(of: base64UrlToStandard(value: of, at: 0, acc: "") + padding)
}

function base64UrlPadding(length: Int): Result<String, CryptoError> {
  return match length % 4 {
    Err(_) => Err(CryptoError(message: "crypto.decodeBase64UrlUnpadded length overflow")),
    Ok(1) => Err(CryptoError(message: "crypto.decodeBase64UrlUnpadded has an invalid length")),
    Ok(2) => Ok("=="),
    Ok(3) => Ok("="),
    Ok(_) => Ok(""),
  }
}

function stripBase64Padding(value: String): String {
  let length = string.length(of: value)
  if (length == 0) {
    return value
  }
  let before = match length - 1 | Err(_) => 0 | Ok(found) => found
  return if (string.slice(of: value, from: before, to: length) == "=") {
    produce stripBase64Padding(value: string.slice(of: value, from: 0, to: before))
  } else {
    produce value
  }
}

function base64ToUrl(value: String, at: Int, acc: String): String {
  let length = string.length(of: value)
  if (at == length) {
    return acc
  }
  let next = match at + 1 | Err(_) => length | Ok(found) => found
  let character = string.slice(of: value, from: at, to: next)
  let encoded = if (character == "+") {
    produce "-"
  } else if (character == "/") {
    produce "_"
  } else {
    produce character
  }
  return base64ToUrl(value: value, at: next, acc: acc + encoded)
}

function base64UrlToStandard(value: String, at: Int, acc: String): String {
  let length = string.length(of: value)
  if (at == length) {
    return acc
  }
  let next = match at + 1 | Err(_) => length | Ok(found) => found
  let character = string.slice(of: value, from: at, to: next)
  let encoded = if (character == "-") {
    produce "+"
  } else if (character == "_") {
    produce "/"
  } else {
    produce character
  }
  return base64UrlToStandard(value: value, at: next, acc: acc + encoded)
}

function base64UrlCharactersValid(value: String, at: Int): Int {
  let length = string.length(of: value)
  if (at == length) {
    return 1
  }
  return match at + 1 {
    Err(_) => 0,
    Ok(next) => {
      let character = string.slice(of: value, from: at, to: next)
      let byte = string.firstUtf8Byte(of: character)
      if ((byte >= 65 && byte <= 90)
        || (byte >= 97 && byte <= 122)
        || (byte >= 48 && byte <= 57)
        || byte == 45 || byte == 95) {
        produce base64UrlCharactersValid(value: value, at: next)
      } else {
        produce 0
      }
    },
  }
}

export function xor(left: Bytes, right: Bytes): Result<Bytes, CryptoError> {
  return rawXor(left, right)
}

/// Verify a signature over `message` using DER SubjectPublicKeyInfo bytes.
/// Invalid signatures are `Ok(false)`; malformed inputs or an unavailable
/// host crypto provider are explicit errors.
export async function verifySignature(
  algorithm: SignatureAlgorithm,
  subjectPublicKeyInfo: Bytes,
  message: Bytes,
  signature: Bytes,
): AsyncResult<Bool, CryptoError> {
  let hostAlgorithm = try validateSignatureInput(
    algorithm: algorithm,
    subjectPublicKeyInfo: subjectPublicKeyInfo,
    message: message,
    signature: signature,
  )
  return await rawVerifySignature(
    algorithm: hostAlgorithm,
    subjectPublicKeyInfo: subjectPublicKeyInfo,
    message: message,
    signature: signature,
  )
}

/// Native synchronous form for bounded protocol handshakes that cannot
/// suspend while holding a linear transport. Web applications should use the
/// asynchronous `verifySignature` form backed by Web Crypto.
export function verifySignatureSync(
  algorithm: SignatureAlgorithm,
  subjectPublicKeyInfo: Bytes,
  message: Bytes,
  signature: Bytes,
): Result<Bool, CryptoError> {
  let hostAlgorithm = try validateSignatureInput(
    algorithm: algorithm,
    subjectPublicKeyInfo: subjectPublicKeyInfo,
    message: message,
    signature: signature,
  )
  return rawVerifySignatureSync(
    algorithm: hostAlgorithm,
    subjectPublicKeyInfo: subjectPublicKeyInfo,
    message: message,
    signature: signature,
  )
}

function validateSignatureInput(
  algorithm: SignatureAlgorithm,
  subjectPublicKeyInfo: Bytes,
  message: Bytes,
  signature: Bytes,
): Result<String, CryptoError> {
  if (bytes.length(of: message) > 67108864) {
    return Err(CryptoError(message: "crypto.verifySignature: message exceeds 64 MiB"))
  }
  let keyLength = bytes.length(of: subjectPublicKeyInfo)
  let signatureLength = bytes.length(of: signature)
  return match algorithm {
    Ed25519 => if (keyLength == 44 && signatureLength == 64) {
      produce Ok("ed25519")
    } else {
      produce Err(CryptoError(
        message: "crypto.verifySignature: malformed Ed25519 key or signature length",
      ))
    },
    EcdsaP256Sha256 => if (keyLength == 91
      && signatureLength >= 8 && signatureLength <= 80) {
      produce Ok("ecdsa-p256-sha256")
    } else {
      produce Err(CryptoError(
        message: "crypto.verifySignature: malformed P-256 key or signature length",
      ))
    },
  }
}

/// Constant-time comparison for fixed-size authentication values. A closed
/// result avoids accidentally treating the comparison as ordinary data.
export function secureCompare(left: Bytes, right: Bytes): SecureComparison {
  let length = bytes.length(of: left)
  if (length != bytes.length(of: right)) {
    return Different
  }
  return if (rawConstantTimeEqual(left: left, right: right)) {
    produce Same
  } else {
    produce Different
  }
}

/// Lowercase hexadecimal is a portable textual encoding, implemented above
/// the byte primitives rather than duplicated in target runtimes.
export function encodeHex(of: Bytes): String {
  return encodeHexFrom(value: of, at: 0, acc: "")
}

export function randomHex(byteCount: Int): Result<String, CryptoError> {
  let value = try randomBytes(count: byteCount)
  return Ok(encodeHex(of: value))
}

export async function sha256Hex(of: String): AsyncResult<String, CryptoError> {
  let digest = try await sha256(of: bytes.fromUtf8(of: of))
  return Ok(encodeHex(of: digest))
}

function encodeHexFrom(value: Bytes, at: Int, acc: String): String {
  if (at == bytes.length(of: value)) {
    return acc
  }
  let byte = match bytes.readU8(of: value, at: at) {
    Ok(found) => found,
    Err(_) => panic("crypto.encodeHex byte index invariant"),
  }
  let high = match byte / 16 | Ok(found) => found | Err(_) => panic("crypto.encodeHex division invariant")
  let low = match byte % 16 | Ok(found) => found | Err(_) => panic("crypto.encodeHex modulo invariant")
  let next = match at + 1 | Ok(found) => found | Err(_) => panic("crypto.encodeHex index overflow")
  return encodeHexFrom(
    value: value,
    at: next,
    acc: acc + hexDigit(value: high) + hexDigit(value: low),
  )
}

function hexDigit(value: Int): String {
  return match value {
    0 => "0", 1 => "1", 2 => "2", 3 => "3", 4 => "4", 5 => "5",
    6 => "6", 7 => "7", 8 => "8", 9 => "9", 10 => "a", 11 => "b",
    12 => "c", 13 => "d", 14 => "e", 15 => "f",
    _ => panic("crypto.encodeHex nibble invariant"),
  }
}

// ─── Portable hash kernels (POSIX fallback bodies) ────────────────────────
// Formerly the separate module crypto_hash.uno. They live here so that web
// builds, whose `implements` block replaces every caller above, never reach
// the POSIX word-schedule storage below.
// The only host-shaped object is explicit caller-owned uint32_t workspace;
// all algorithm state, padding, validation, and ownership live in Uno.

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

function portableSha1(of: Bytes): Bytes {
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

function portableSha256(of: Bytes): Bytes {
  let state = sha256Words(of: of)
  return sha256Bytes(state: state)
}

function portableHmacSha256(key: Bytes, data: Bytes): Bytes {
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

function portablePbkdf2Sha256(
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
    produce xorWord(left: and(left: b, right: c), right: and(
      left: not(of: b),
      right: d,
    ))
  } else if (round < 40) {
    produce xorWord(left: xorWord(left: b, right: c), right: d)
  } else if (round < 60) {
    produce xorWord(
      left: xorWord(
        left: and(left: b, right: c),
        right: and(left: b, right: d),
      ),
      right: and(left: c, right: d),
    )
  } else {
    produce xorWord(left: xorWord(left: b, right: c), right: d)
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
    of: xorWord(
      left: xorWord(left: third, right: eighth),
      right: xorWord(left: fourteenth, right: sixteenth),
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
  let sum1 = xorWord(
    left: xorWord(
      left: u32.rotateRight(of: e, by: 6),
      right: u32.rotateRight(of: e, by: 11),
    ),
    right: u32.rotateRight(of: e, by: 25),
  )
  let choice = xorWord(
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
  let sum0 = xorWord(
    left: xorWord(
      left: u32.rotateRight(of: a, by: 2),
      right: u32.rotateRight(of: a, by: 13),
    ),
    right: u32.rotateRight(of: a, by: 22),
  )
  let majority = xorWord(
    left: xorWord(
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
  let sigma0 = xorWord(
    left: xorWord(
      left: u32.rotateRight(of: earlier, by: 7),
      right: u32.rotateRight(of: earlier, by: 18),
    ),
    right: u32.logicalShiftRight(of: earlier, by: 3),
  )
  let sigma1 = xorWord(
    left: xorWord(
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
    first: xorWordByte(left: hmacKeyByte(key: key, at: at), right: pad),
    second: xorWordByte(left: hmacKeyByte(key: key, at: exactAdd(left: at, right: 1)), right: pad),
    third: xorWordByte(left: hmacKeyByte(key: key, at: exactAdd(left: at, right: 2)), right: pad),
    fourth: xorWordByte(left: hmacKeyByte(key: key, at: exactAdd(left: at, right: 3)), right: pad),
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
    a: xorWord(left: left.a, right: right.a),
    b: xorWord(left: left.b, right: right.b),
    c: xorWord(left: left.c, right: right.c),
    d: xorWord(left: left.d, right: right.d),
    e: xorWord(left: left.e, right: right.e),
    f: xorWord(left: left.f, right: right.f),
    g: xorWord(left: left.g, right: right.g),
    h: xorWord(left: left.h, right: right.h),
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

function xorWord(left: U32, right: U32): U32 {
  return u32.bitXor(left: left, right: right)
}

function not(of: U32): U32 {
  return u32.bitNot(of: of)
}

function xorWordByte(left: Int, right: Int): Int {
  return u32.toInt(of: xorWord(left: wordFromInt(value: left), right: wordFromInt(value: right)))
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


function reverseBytes(of: List<Bytes>, acc: List<Bytes>): List<Bytes> {
  return match of {
    [] => acc,
    [head, ...tail] => reverseBytes(of: tail, acc: list.prepend(item: head, onto: acc)),
  }
}

// Portable streaming kernels. Unlike the one-shot kernels above, these use
// only Uno values (a 16-word message window instead of host word storage), so
// they serve both the web target and POSIX hosts without libcrypto.

type PortableWords =
  | Sha1Words(state: Sha1State)
  | Sha256Words(state: Sha256State)

// `pending` holds fewer than 64 bytes; `processed` counts compressed bytes.
type PortableDigest = PortableDigest(
  words: PortableWords,
  pending: Bytes,
  processed: Int,
)

type MessageWindow = MessageWindow(
  w0: U32, w1: U32, w2: U32, w3: U32, w4: U32, w5: U32, w6: U32, w7: U32,
  w8: U32, w9: U32, w10: U32, w11: U32, w12: U32, w13: U32, w14: U32, w15: U32,
)

let digestPadding: Bytes = bytes.fromIntList(of: [
  128, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
])

function portableHmacStart(key: Bytes): =DigestState {
  let blockKey = if (bytes.length(of: key) > 64) {
    produce portableWordsBytes(words: finishPortable(digest: absorbPortable(
      digest: PortableDigest(
        words: Sha256Words(state: sha256InitialState),
        pending: bytes.empty,
        processed: 0,
      ),
      chunk: key,
    )))
  } else {
    produce key
  }
  return PortableHmacState(
    inner: PortableDigest(
      words: Sha256Words(state: sha256Compress(
        state: sha256InitialState,
        input: hmacPadBlock(key: blockKey, pad: 0x36, at: 63, acc: []),
        at: 0,
      )),
      pending: bytes.empty,
      processed: 64,
    ),
    outer: sha256Compress(
      state: sha256InitialState,
      input: hmacPadBlock(key: blockKey, pad: 0x5c, at: 63, acc: []),
      at: 0,
    ),
  )
}

function hmacPadBlock(key: Bytes, pad: Int, at: Int, acc: List<Int>): Bytes {
  if (at < 0) {
    return bytes.fromIntList(of: acc)
  }
  let keyByte = if (at < bytes.length(of: key)) {
    produce byteAt(input: key, at: at)
  } else {
    produce 0
  }
  return hmacPadBlock(
    key: key,
    pad: pad,
    at: exactSub(left: at, right: 1),
    acc: list.prepend(item: xorWordByte(left: keyByte, right: pad), onto: acc),
  )
}

function portableHmacBytes(inner: PortableDigest, outer: Sha256State): Bytes {
  let innerDigest = portableWordsBytes(words: finishPortable(digest: inner))
  return portableWordsBytes(words: finishPortable(digest: absorbPortable(
    digest: PortableDigest(
      words: Sha256Words(state: outer),
      pending: bytes.empty,
      processed: 64,
    ),
    chunk: innerDigest,
  )))
}

function absorbPortable(digest: PortableDigest, chunk: Bytes): PortableDigest {
  let PortableDigest(words, pending, processed) = digest
  let pendingLength = bytes.length(of: pending)
  let chunkLength = bytes.length(of: chunk)
  let needed = exactSub(left: 64, right: pendingLength)
  if (chunkLength < needed) {
    return PortableDigest(
      words: words,
      pending: bytes.concat(left: pending, right: chunk),
      processed: processed,
    )
  }
  let start = if (pendingLength == 0) {
    produce 0
  } else {
    produce needed
  }
  let afterPending = if (pendingLength == 0) {
    produce words
  } else {
    produce compressPortableBlock(
      words: words,
      input: bytes.concat(left: pending, right: bytes.slice(of: chunk, from: 0, to: needed)),
      at: 0,
    )
  }
  let fullEnd = exactAdd(
    left: start,
    right: exactMul(
      left: quotient(value: exactSub(left: chunkLength, right: start), divisor: 64),
      right: 64,
    ),
  )
  return PortableDigest(
    words: compressPortableBlocks(words: afterPending, input: chunk, at: start, end: fullEnd),
    pending: bytes.slice(of: chunk, from: fullEnd, to: chunkLength),
    processed: exactAdd(left: exactAdd(left: processed, right: pendingLength), right: fullEnd),
  )
}

// The portable kernels count message bytes in Int, whose largest value is
// 2^53 - 1 on every target; 8 times that is still below FIPS 180-4's 2^64-bit
// message limit. A stream that would pass the Int bound fails explicitly.
let portableMaximumBytes: Int = 9007199254740991

let portableLengthError: CryptoError = CryptoError(
  message: "crypto.digestUpdate: portable stream exceeds 2^53 - 1 bytes",
)

function portableRemaining(digest: PortableDigest): Int {
  let PortableDigest(_, pending, processed) = digest
  return exactSub(
    left: exactSub(left: portableMaximumBytes, right: processed),
    right: bytes.length(of: pending),
  )
}

// FIPS 180-4 section 5.1.1: 0x80, zeros to 56 mod 64, then the 64-bit
// big-endian message bit length. The bit length is split into 32-bit words
// from the byte count (2^29 bytes = 2^32 bits) so it is never multiplied out.
function finishPortable(digest: PortableDigest): PortableWords {
  let PortableDigest(words, pending, processed) = digest
  let pendingLength = bytes.length(of: pending)
  let paddingLength = if (pendingLength < 56) {
    produce exactSub(left: 56, right: pendingLength)
  } else {
    produce exactSub(left: 120, right: pendingLength)
  }
  let totalBytes = exactAdd(left: processed, right: pendingLength)
  let highBits = quotient(value: totalBytes, divisor: 536870912)
  let lowBits = exactMul(left: modulo(value: totalBytes, divisor: 536870912), right: 8)
  let tail = bytes.concat(
    left: bytes.concat(
      left: pending,
      right: bytes.slice(of: digestPadding, from: 0, to: paddingLength),
    ),
    right: bytes.fromIntList(of: [
      integerByte(value: highBits, fromRight: 3), integerByte(value: highBits, fromRight: 2),
      integerByte(value: highBits, fromRight: 1), integerByte(value: highBits, fromRight: 0),
      integerByte(value: lowBits, fromRight: 3), integerByte(value: lowBits, fromRight: 2),
      integerByte(value: lowBits, fromRight: 1), integerByte(value: lowBits, fromRight: 0),
    ]),
  )
  return compressPortableBlocks(
    words: words,
    input: tail,
    at: 0,
    end: bytes.length(of: tail),
  )
}

function portableWordsBytes(words: PortableWords): Bytes {
  return match words {
    Sha1Words(state) => sha1Bytes(state: state),
    Sha256Words(state) => sha256Bytes(state: state),
  }
}

function compressPortableBlocks(
  words: PortableWords,
  input: Bytes,
  at: Int,
  end: Int,
): PortableWords {
  if (at >= end) {
    return words
  }
  return compressPortableBlocks(
    words: compressPortableBlock(words: words, input: input, at: at),
    input: input,
    at: exactAdd(left: at, right: 64),
    end: end,
  )
}

function compressPortableBlock(words: PortableWords, input: Bytes, at: Int): PortableWords {
  return match words {
    Sha1Words(state) => Sha1Words(state: sha1Compress(state: state, input: input, at: at)),
    Sha256Words(state) => Sha256Words(state: sha256Compress(state: state, input: input, at: at)),
  }
}

function loadMessageWindow(input: Bytes, at: Int): MessageWindow {
  return MessageWindow(
    w0: blockWord(input: input, at: at, word: 0),
    w1: blockWord(input: input, at: at, word: 1),
    w2: blockWord(input: input, at: at, word: 2),
    w3: blockWord(input: input, at: at, word: 3),
    w4: blockWord(input: input, at: at, word: 4),
    w5: blockWord(input: input, at: at, word: 5),
    w6: blockWord(input: input, at: at, word: 6),
    w7: blockWord(input: input, at: at, word: 7),
    w8: blockWord(input: input, at: at, word: 8),
    w9: blockWord(input: input, at: at, word: 9),
    w10: blockWord(input: input, at: at, word: 10),
    w11: blockWord(input: input, at: at, word: 11),
    w12: blockWord(input: input, at: at, word: 12),
    w13: blockWord(input: input, at: at, word: 13),
    w14: blockWord(input: input, at: at, word: 14),
    w15: blockWord(input: input, at: at, word: 15),
  )
}

function blockWord(input: Bytes, at: Int, word: Int): U32 {
  let first = exactAdd(left: at, right: exactMul(left: word, right: 4))
  return wordFromBytes(
    first: byteAt(input: input, at: first),
    second: byteAt(input: input, at: exactAdd(left: first, right: 1)),
    third: byteAt(input: input, at: exactAdd(left: first, right: 2)),
    fourth: byteAt(input: input, at: exactAdd(left: first, right: 3)),
  )
}

// Slide the 16-word schedule window by one, appending the next word.
function shiftWindow(window: MessageWindow, incoming: U32): MessageWindow {
  return MessageWindow(
    w0: window.w1, w1: window.w2, w2: window.w3, w3: window.w4,
    w4: window.w5, w5: window.w6, w6: window.w7, w7: window.w8,
    w8: window.w9, w9: window.w10, w10: window.w11, w11: window.w12,
    w12: window.w13, w13: window.w14, w14: window.w15, w15: incoming,
  )
}

function sha256Compress(state: Sha256State, input: Bytes, at: Int): Sha256State {
  let worked = sha256WindowRounds(
    working: state,
    window: loadMessageWindow(input: input, at: at),
    round: 0,
  )
  return Sha256State(
    a: addWrap(left: state.a, right: worked.a),
    b: addWrap(left: state.b, right: worked.b),
    c: addWrap(left: state.c, right: worked.c),
    d: addWrap(left: state.d, right: worked.d),
    e: addWrap(left: state.e, right: worked.e),
    f: addWrap(left: state.f, right: worked.f),
    g: addWrap(left: state.g, right: worked.g),
    h: addWrap(left: state.h, right: worked.h),
  )
}

function sha256WindowRounds(
  working: Sha256State,
  window: MessageWindow,
  round: Int,
): Sha256State {
  if (round == 64) {
    return working
  }
  let a = working.a
  let e = working.e
  let sum1 = xorWord(
    left: xorWord(
      left: u32.rotateRight(of: e, by: 6),
      right: u32.rotateRight(of: e, by: 11),
    ),
    right: u32.rotateRight(of: e, by: 25),
  )
  let choice = xorWord(
    left: and(left: e, right: working.f),
    right: and(left: not(of: e), right: working.g),
  )
  let temp1 = addWrap(
    left: addWrap(
      left: addWrap(
        left: addWrap(left: working.h, right: sum1),
        right: choice,
      ),
      right: wordFromInt(value: sha256Constant(round: round)),
    ),
    right: window.w0,
  )
  let sum0 = xorWord(
    left: xorWord(
      left: u32.rotateRight(of: a, by: 2),
      right: u32.rotateRight(of: a, by: 13),
    ),
    right: u32.rotateRight(of: a, by: 22),
  )
  let majority = xorWord(
    left: xorWord(
      left: and(left: a, right: working.b),
      right: and(left: a, right: working.c),
    ),
    right: and(left: working.b, right: working.c),
  )
  let sigma0 = xorWord(
    left: xorWord(
      left: u32.rotateRight(of: window.w1, by: 7),
      right: u32.rotateRight(of: window.w1, by: 18),
    ),
    right: u32.logicalShiftRight(of: window.w1, by: 3),
  )
  let sigma1 = xorWord(
    left: xorWord(
      left: u32.rotateRight(of: window.w14, by: 17),
      right: u32.rotateRight(of: window.w14, by: 19),
    ),
    right: u32.logicalShiftRight(of: window.w14, by: 10),
  )
  let incoming = addWrap(
    left: addWrap(left: addWrap(left: window.w0, right: sigma0), right: window.w9),
    right: sigma1,
  )
  return sha256WindowRounds(
    working: Sha256State(
      a: addWrap(left: temp1, right: addWrap(left: sum0, right: majority)),
      b: a,
      c: working.b,
      d: working.c,
      e: addWrap(left: working.d, right: temp1),
      f: e,
      g: working.f,
      h: working.g,
    ),
    window: shiftWindow(window: window, incoming: incoming),
    round: exactAdd(left: round, right: 1),
  )
}

function sha1Compress(state: Sha1State, input: Bytes, at: Int): Sha1State {
  let worked = sha1WindowRounds(
    working: state,
    window: loadMessageWindow(input: input, at: at),
    round: 0,
  )
  return Sha1State(
    a: addWrap(left: state.a, right: worked.a),
    b: addWrap(left: state.b, right: worked.b),
    c: addWrap(left: state.c, right: worked.c),
    d: addWrap(left: state.d, right: worked.d),
    e: addWrap(left: state.e, right: worked.e),
  )
}

function sha1WindowRounds(
  working: Sha1State,
  window: MessageWindow,
  round: Int,
): Sha1State {
  if (round == 80) {
    return working
  }
  let b = working.b
  let c = working.c
  let d = working.d
  let mixed = if (round < 20) {
    produce xorWord(left: and(left: b, right: c), right: and(left: not(of: b), right: d))
  } else if (round < 40) {
    produce xorWord(left: xorWord(left: b, right: c), right: d)
  } else if (round < 60) {
    produce xorWord(
      left: xorWord(left: and(left: b, right: c), right: and(left: b, right: d)),
      right: and(left: c, right: d),
    )
  } else {
    produce xorWord(left: xorWord(left: b, right: c), right: d)
  }
  let constant = if (round < 20) {
    produce 0x5a827999
  } else if (round < 40) {
    produce 0x6ed9eba1
  } else if (round < 60) {
    produce 0x8f1bbcdc
  } else {
    produce 0xca62c1d6
  }
  let temp = addWrap(
    left: addWrap(
      left: addWrap(
        left: addWrap(left: u32.rotateLeft(of: working.a, by: 5), right: mixed),
        right: working.e,
      ),
      right: wordFromInt(value: constant),
    ),
    right: window.w0,
  )
  let incoming = u32.rotateLeft(
    of: xorWord(
      left: xorWord(left: window.w13, right: window.w8),
      right: xorWord(left: window.w2, right: window.w0),
    ),
    by: 1,
  )
  return sha1WindowRounds(
    working: Sha1State(
      a: temp,
      b: working.a,
      c: u32.rotateLeft(of: b, by: 30),
      d: c,
      e: d,
    ),
    window: shiftWindow(window: window, incoming: incoming),
    round: exactAdd(left: round, right: 1),
  )
}
