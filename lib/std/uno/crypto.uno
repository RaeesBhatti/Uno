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
import "uno:managed_storage" as managedStorage
import {
  type =Reservation,
  type =Storage,
  NullStorage,
  PresentStorage,
} from "uno:managed_storage"
import "uno:string"
import "file:./crypto_hash.uno" as hash
import "file:./crypto_provider.uno" as provider
import { type ProviderError } from "file:./crypto_provider.uno"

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
  type "size_t" as CompareSize(value: Int)
  type "int" as CompareStatus(value: Int)
  type "void *" as StorageObservation
  function "memset" as hostFill(
    destination: *Storage,
    value: FillByte,
    count: HostSize,
  ): StorageObservation
  function "timingsafe_bcmp" as hostConstantTimeCompare(
    left: *Bytes,
    right: *Bytes,
    length: CompareSize,
  ): CompareStatus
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

async function rawSha1(of: Bytes): AsyncResult<Bytes, CryptoError> {
  return Ok(hash.sha1(of: of))
}

function rawSha1Sync(of: Bytes): Result<Bytes, CryptoError> {
  return Ok(hash.sha1(of: of))
}

async function rawSha256(of: Bytes): AsyncResult<Bytes, CryptoError> {
  return Ok(hash.sha256(of: of))
}

function rawSha256Sync(of: Bytes): Result<Bytes, CryptoError> {
  return Ok(hash.sha256(of: of))
}

async function rawHmacSha256(
  key: Bytes,
  data: Bytes,
): AsyncResult<Bytes, CryptoError> {
  return Ok(hash.hmacSha256(key: key, data: data))
}

function rawHmacSha256Sync(
  key: Bytes,
  data: Bytes,
): Result<Bytes, CryptoError> {
  return Ok(hash.hmacSha256(key: key, data: data))
}

async function rawPbkdf2Sha256(
  password: Bytes,
  salt: Bytes,
  iterations: Int,
  keyLength: Int,
): AsyncResult<Bytes, CryptoError> {
  return Ok(hash.pbkdf2Sha256(
    password: password,
    salt: salt,
    iterations: iterations,
    keyLength: keyLength,
  ))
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

/// PBKDF2-HMAC-SHA-256. The host boundary enforces 1…1,000,000 iterations and
/// a 1…1024-byte result so attacker-controlled work and allocation are bounded.
export async function pbkdf2Sha256(
  password: Bytes,
  salt: Bytes,
  iterations: Int,
  keyLength: Int,
): AsyncResult<Bytes, CryptoError> {
  if (iterations < 1 || iterations > 1000000) {
    return Err(CryptoError(
      message: "crypto.pbkdf2Sha256: iterations must be between 1 and 1000000",
    ))
  }
  if (keyLength < 1 || keyLength > 1024) {
    return Err(CryptoError(
      message: "crypto.pbkdf2Sha256: keyLength must be between 1 and 1024",
    ))
  }
  if (bytes.length(of: password) > 67108864 || bytes.length(of: salt) > 67108864) {
    return Err(CryptoError(
      message: "crypto.pbkdf2Sha256: password and salt must each fit within 64 MiB",
    ))
  }
  return await rawPbkdf2Sha256(password, salt, iterations, keyLength)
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
  return if (hostConstantTimeCompare(
    left: *left,
    right: *right,
    length: CompareSize(value: length),
  ).value == 0) {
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
