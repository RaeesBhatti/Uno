import "uno:bytes" as bytes
import { type Bytes } from "uno:bytes"
import "uno:crypto" as crypto
import {
  type =HmacSha256,
  type =Sha1Hasher,
  type =Sha256Hasher,
  type CryptoError,
  CryptoError,
} from "uno:crypto"
import "uno:string"
import "uno:log"

type TestFailure = TestFailure(message: String)

// Target-neutral streaming digests: the web target (and POSIX without
// libcrypto) uses the portable Uno kernels, native POSIX uses OpenSSL; both
// must match these Node node:crypto vectors. AES-GCM streaming has no Web
// Crypto equivalent, so its start must be an explicit CryptoError on the web.
// Exit status is the number of failed checks.

function add(left: Int, right: Int): Int {
  return match left + right | Ok(value) => value | Err(_) => left
}

function sub(left: Int, right: Int): Int {
  return match left - right | Ok(value) => value | Err(_) => left
}

function doubled(of: Bytes, times: Int): Bytes {
  return if (times == 0) {
    produce of
  } else {
    produce doubled(of: bytes.concat(left: of, right: of), times: sub(left: times, right: 1))
  }
}

// 1, 7, 63, 64, 65, ... byte chunks.
function chunkEnd(at: Int, length: Int, step: Int): Int {
  let size = match step % 5 | Ok(index) => match index {
    0 => 1, 1 => 7, 2 => 63, 3 => 64, _ => 65,
  } | Err(_) => 1
  let end = add(left: at, right: size)
  return if (end > length) { produce length } else { produce end }
}

function feedSha256(hasher: =Sha256Hasher, data: Bytes, at: Int, step: Int): =Sha256Hasher {
  let length = bytes.length(of: data)
  if (at >= length) {
    return hasher
  }
  let end = chunkEnd(at: at, length: length, step: step)
  return feedSha256(
    hasher: crypto.sha256Update(hasher: hasher, chunk: bytes.slice(of: data, from: at, to: end)),
    data: data,
    at: end,
    step: add(left: step, right: 1),
  )
}

function feedSha1(hasher: =Sha1Hasher, data: Bytes, at: Int, step: Int): =Sha1Hasher {
  let length = bytes.length(of: data)
  if (at >= length) {
    return hasher
  }
  let end = chunkEnd(at: at, length: length, step: step)
  return feedSha1(
    hasher: crypto.sha1Update(hasher: hasher, chunk: bytes.slice(of: data, from: at, to: end)),
    data: data,
    at: end,
    step: add(left: step, right: 1),
  )
}

function feedHmac(mac: =HmacSha256, data: Bytes, at: Int, step: Int): =HmacSha256 {
  let length = bytes.length(of: data)
  if (at >= length) {
    return mac
  }
  let end = chunkEnd(at: at, length: length, step: step)
  return feedHmac(
    mac: crypto.hmacSha256Update(mac: mac, chunk: bytes.slice(of: data, from: at, to: end)),
    data: data,
    at: end,
    step: add(left: step, right: 1),
  )
}

function failures(actual: Result<Bytes, CryptoError>, expected: String): Int {
  return match actual {
    Ok(value) => if (crypto.encodeHex(of: value) == expected) { produce 0 } else { produce 1 },
    Err(_) => 1,
  }
}

function checks(): Result<Int, TestFailure> {
  let empty = bytes.empty
  let nul = bytes.u8List(of: [0, 0, 255, 0])
  let text = doubled(of: bytes.fromUtf8(of: "0123456789abcdef"), times: 6)
  let longKey = bytes.concat(left: doubled(of: bytes.fromUtf8(of: "k"), times: 6), right: bytes.fromUtf8(of: "k"))
  let digests = add(
    left: add(
      left: failures(
        actual: crypto.sha256Finish(hasher: feedSha256(hasher: crypto.sha256Start(), data: empty, at: 0, step: 0)),
        expected: "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
      ),
      right: failures(
        actual: crypto.sha256Finish(hasher: feedSha256(hasher: crypto.sha256Start(), data: text, at: 0, step: 0)),
        expected: "4613a38a7f79ada3fc343ea4de1488f8828f0fe602d8cb7bdce958040b204b8b",
      ),
    ),
    right: add(
      left: failures(
        actual: crypto.sha1Finish(hasher: feedSha1(hasher: crypto.sha1Start(), data: text, at: 0, step: 0)),
        expected: "e6dd1ad2ee0096d6432c2f83f958fab8776ca9b8",
      ),
      right: add(
        left: failures(
          actual: crypto.hmacSha256Finish(mac: feedHmac(mac: crypto.hmacSha256Start(key: longKey), data: text, at: 0, step: 0)),
          expected: "1e2e80f25838e510c89340a811c9e50cc3660079b8ab40691df34273efc803c7",
        ),
        right: failures(
          actual: crypto.hmacSha256Finish(mac: feedHmac(mac: crypto.hmacSha256Start(key: bytes.u8List(of: [0, 1, 0])), data: nul, at: 0, step: 0)),
          expected: "9c53cfddb8e1aabe78007d8abc96dc52d7c4ae33aed85a715552712d0f64fb75",
        ),
      ),
    ),
  )
  crypto.sha256Abort(hasher: crypto.sha256Update(hasher: crypto.sha256Start(), chunk: text))
  let key = match crypto.aes256GcmKey(value: doubled(of: bytes.u8(of: 7), times: 5)) | Ok(value) => value | Err(_) => try Err(TestFailure(message: "test key"))
  let nonce = match crypto.gcmNonce(value: bytes.u8List(of: [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12])) | Ok(value) => value | Err(_) => try Err(TestFailure(message: "test nonce"))
  let gcm = match crypto.aes256GcmSealStart(key: key, nonce: nonce, associatedData: empty) {
    Ok(=sealer) => {
      crypto.aes256GcmSealAbort(sealer: sealer)
      produce 0
    },
    // Destructuring the constructor checks the web error's ADT identity.
    Err(CryptoError(message)) => if (string.contains(of: message, substring: "crypto.aes256GcmSealStart")) {
      produce 0
    } else {
      produce 1
    },
  }
  return Ok(add(left: digests, right: gcm))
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
