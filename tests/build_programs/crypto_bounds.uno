import "uno:bytes" as bytes
import "uno:crypto" as crypto
import { type CryptoError, Ed25519 } from "uno:crypto"

type Outcome =
  | Rejected
  | Accepted

function randomOutcome(count: Int): Outcome {
  return match crypto.randomBytes(count) | Ok(_) => Accepted | Err(_) => Rejected
}

function xorOutcome(unused: Int): Outcome {
  if (unused != 0) {
    return Accepted
  }

  return match crypto.xor(left: bytes.fromIntList(of: [1]), right: bytes.fromIntList(of: [1, 2])) {
    Ok(_) => Accepted,
    Err(_) => Rejected,
  }
}

export async function main(): AsyncResult<Int, CryptoError> {
  let invalidIterations = await crypto.pbkdf2Sha256(password: bytes.empty, salt: bytes.empty, iterations: 0, keyLength: 32)
  let invalidLength = await crypto.pbkdf2Sha256(password: bytes.empty, salt: bytes.empty, iterations: 1, keyLength: 0)
  let invalidSignature = await crypto.verifySignature(
    algorithm: Ed25519,
    subjectPublicKeyInfo: bytes.empty,
    message: bytes.empty,
    signature: bytes.empty,
  )
  let invalidAesKey = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0] |> bytes.fromIntList |> crypto.aes256GcmKey
  let invalidNonce = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0] |> bytes.fromIntList |> crypto.gcmNonce
  let invalidTag = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0] |> bytes.fromIntList |> crypto.aes256GcmSealed

  return Ok(
    randomOutcome(count: -1) == Rejected && randomOutcome(count: 67108865) == Rejected && xorOutcome(unused: 0) == Rejected && (match invalidIterations | Err(_) => true | Ok(_) => false) && (match invalidLength | Err(_) => true | Ok(_) => false) && (match invalidSignature | Err(_) => true | Ok(_) => false) && (match invalidAesKey | Err(_) => true | Ok(_) => false) && (match invalidNonce | Err(_) => true | Ok(_) => false) && (match invalidTag | Err(_) => true | Ok(_) => false) ? 0 : 1,
  )
}
