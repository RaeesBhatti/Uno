import "uno:bytes"
import "uno:crypto" as crypto
import { type CryptoError } from "uno:crypto"

/// NIST AES-256-GCM vector plus negative authentication coverage. This runs
/// unchanged against native OpenSSL and browser Web Crypto.
export async function main(): AsyncResult<Int, CryptoError> {
  let keyBytes = bytes.fromIntList(of: [
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
  ])
  let nonceBytes = bytes.fromIntList(of: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
  let plaintext = bytes.fromIntList(of: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
  let key = try crypto.aes256GcmKey(value: keyBytes)
  let nonce = try crypto.gcmNonce(value: nonceBytes)
  let sealed = try await crypto.aes256GcmSeal(
    key: key,
    nonce: nonce,
    plaintext: plaintext,
    associatedData: bytes.empty,
  )
  if (crypto.encodeHex(of: crypto.sealedBytes(sealed: sealed))
    != "cea7403d4d606b6e074ec5d3baf39d18d0d1c8a799996bf0265b98b5d48ab919") {
    return Ok(1)
  }
  let opened = try await crypto.aes256GcmOpen(
    key: key,
    nonce: nonce,
    sealed: sealed,
    associatedData: bytes.empty,
  )
  if (bytes.toIntList(of: opened) != bytes.toIntList(of: plaintext)) {
    return Ok(2)
  }

  let tamperedBytes = bytes.fromIntList(of: [
    206, 167, 64, 61, 77, 96, 107, 110, 7, 78, 197, 211, 186, 243, 157, 24,
    208, 209, 200, 167, 153, 153, 107, 240, 38, 91, 152, 181, 212, 138, 185, 24,
  ])
  let tampered = try crypto.aes256GcmSealed(value: tamperedBytes)
  return match await crypto.aes256GcmOpen(
    key: key,
    nonce: nonce,
    sealed: tampered,
    associatedData: bytes.empty,
  ) {
    Err(_) => Ok(0),
    Ok(_) => Ok(3),
  }
}
