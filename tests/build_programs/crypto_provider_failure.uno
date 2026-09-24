import "uno:bytes" as bytes
import "uno:crypto" as crypto
import { type CryptoError } from "uno:crypto"

// Run under a host policy that makes libcrypto unavailable, or exposes an
// intentionally incomplete library first. Both loader failures must remain an
// ordinary CryptoError rather than a crash, leak, or fabricated success.
export function main(): Result<Int, CryptoError> {
  let key = try crypto.aes256GcmKey(value: bytes.fromIntList(of: [
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
  ]))
  let nonce = try crypto.gcmNonce(value: bytes.fromIntList(of: [
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
  ]))
  return Ok(match crypto.aes256GcmSealSync(
    key: key,
    nonce: nonce,
    plaintext: bytes.empty,
    associatedData: bytes.empty,
  ) {
    Err(_) => 0,
    Ok(_) => 1,
  })
}
