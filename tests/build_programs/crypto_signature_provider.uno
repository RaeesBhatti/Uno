import "uno:bytes" as bytes
import "uno:crypto" as crypto
import { type CryptoError, Ed25519, EcdsaP256Sha256 } from "uno:crypto"

export function main(): Result<Int, CryptoError> {
  // RFC 8032, section 7.1, test 1. The raw public key is carried in its
  // canonical 44-byte DER SubjectPublicKeyInfo envelope.
  let edKey = try crypto.decodeBase64(
    of: "MCowBQYDK2VwAyEA11qYAYKxCrfVS/7TyWQHOg7hcvPapiMlrwIaaPcHURo=",
  )
  let edSignature = try crypto.decodeBase64(
    of: "5VZDAMNgrHKQhuLMgG6CioSHfx645dl02HPgZSJJAVVfuIIVkKM7rMYeOXAc+bRr0lv18FlbviRlUUFDjnoQCw==",
  )
  let edVerified = try crypto.verifySignatureSync(
    algorithm: Ed25519,
    subjectPublicKeyInfo: edKey,
    message: bytes.empty,
    signature: edSignature,
  )
  if (!edVerified) {
    return Ok(1)
  }
  let changedEdSignature = bytes.concat(
    left: bytes.fromIntList(of: [0]),
    right: bytes.slice(of: edSignature, from: 1, to: 64),
  )
  let changedEdVerified = try crypto.verifySignatureSync(
    algorithm: Ed25519,
    subjectPublicKeyInfo: edKey,
    message: bytes.empty,
    signature: changedEdSignature,
  )
  if (changedEdVerified) {
    return Ok(2)
  }
  let malformedEdKey = bytes.fromIntList(of: [
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
  ])
  let malformedRejected = match crypto.verifySignatureSync(
    algorithm: Ed25519,
    subjectPublicKeyInfo: malformedEdKey,
    message: bytes.empty,
    signature: edSignature,
  ) {
    Err(_) => true,
    Ok(_) => false,
  }
  if (!malformedRejected) {
    return Ok(4)
  }

  // Fixed P-256 key/signature vector. Exercise both accepted signature wire
  // forms: ASN.1 DER and the explicit 64-byte r||s form converted in Uno.
  let p256Key = try crypto.decodeBase64(
    of: "MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAEZv2hEyMD8rEZZ72U6ZiWiCNqfDaKGSmy9H/ZJ6mpYiTiKIePYRkII1u7Dz+tMweNFKGYntyG9rVVPHNMyq9r7w==",
  )
  let p256Message = try crypto.decodeBase64(of: "dW5vIHAyNTYgcHJvdmlkZXI=")
  let p256DerSignature = try crypto.decodeBase64(
    of: "MEYCIQCMkQO7RsyaN0e1YAEgqGIvSJFvxz/VIjOGTeYBh1hnoAIhAO2GrtNTVrQVXCQiLhQ71SM1hkRgRfPPhCHawpk4Y3uM",
  )
  let p256RawSignature = try crypto.decodeBase64(
    of: "jJEDu0bMmjdHtWABIKhiL0iRb8c/1SIzhk3mAYdYZ6Dthq7TU1a0FVwkIi4UO9UjNYZEYEXzz4Qh2sKZOGN7jA==",
  )
  let derVerified = try crypto.verifySignatureSync(
    algorithm: EcdsaP256Sha256,
    subjectPublicKeyInfo: p256Key,
    message: p256Message,
    signature: p256DerSignature,
  )
  let rawVerified = try crypto.verifySignatureSync(
    algorithm: EcdsaP256Sha256,
    subjectPublicKeyInfo: p256Key,
    message: p256Message,
    signature: p256RawSignature,
  )
  return Ok(if (derVerified && rawVerified) { produce 0 } else { produce 3 })
}
