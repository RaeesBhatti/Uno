import "uno:bytes" as bytes
import { type Bytes } from "uno:bytes"
import "uno:crypto" as crypto
import { type CryptoError } from "uno:crypto"
import "posix:io"

// Prints SHA-1, SHA-256 and HMAC-SHA-256 vectors for an external oracle.
// The same output is required with and without a usable host libcrypto.
type Vector = Vector(name: String, key: Bytes, data: Bytes)

function repeated(text: String, times: Int): String {
  return if (times == 0) {
    produce text
  } else {
    produce repeated(text: text + text, times: match times - 1 | Ok(next) => next | Err(_) => 0)
  }
}

async function emit(vectors: List<Vector>): AsyncResult<Int, CryptoError> {
  return match vectors {
    [] => Ok(0),
    [vector, ...rest] => {
      let sha1 = try crypto.sha1Sync(of: vector.data)
      let sha256 = try await crypto.sha256(of: vector.data)
      let sha256Sync = try crypto.sha256Sync(of: vector.data)
      let mac = try await crypto.hmacSha256(key: vector.key, data: vector.data)
      let macSync = try crypto.hmacSha256Sync(key: vector.key, data: vector.data)
      if (crypto.encodeBase64(of: sha256) != crypto.encodeBase64(of: sha256Sync)
        || crypto.encodeBase64(of: mac) != crypto.encodeBase64(of: macSync)) {
        produce Ok(1)
      } else {
        io.print(message: vector.name + ".sha1=" + crypto.encodeBase64(of: sha1))
        io.print(message: vector.name + ".sha256=" + crypto.encodeBase64(of: sha256))
        io.print(message: vector.name + ".hmac=" + crypto.encodeBase64(of: mac))
        produce await emit(vectors: rest)
      }
    },
  }
}

export async function main(): AsyncResult<Int, CryptoError> {
  let large = bytes.fromUtf8(of: repeated(text: "0123456789abcdef", times: 16))
  return await emit(vectors: [
    Vector(name: "empty", key: bytes.empty, data: bytes.empty),
    Vector(name: "abc", key: bytes.fromUtf8(of: "key"), data: bytes.fromUtf8(of: "abc")),
    Vector(name: "nul", key: bytes.fromIntList(of: [0, 1, 0]), data: bytes.fromIntList(of: [0, 0, 255, 0])),
    Vector(name: "block-key", key: bytes.fromUtf8(of: repeated(text: "k", times: 6)), data: bytes.fromUtf8(of: "message")),
    Vector(name: "long-key", key: bytes.fromUtf8(of: repeated(text: "k", times: 6) + "k"), data: bytes.fromUtf8(of: "message")),
    Vector(name: "unicode", key: bytes.fromUtf8(of: "cl\u{E9}"), data: bytes.fromUtf8(of: "d\u{E9}j\u{E0} vu \u{1F511}")),
    Vector(name: "large", key: bytes.fromUtf8(of: "secret"), data: large),
  ])
}
