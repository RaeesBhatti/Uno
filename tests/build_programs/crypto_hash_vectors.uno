import "uno:bytes" as bytes
import "uno:crypto" as crypto
import { type CryptoError } from "uno:crypto"

export async function main(): AsyncResult<Int, CryptoError> {
  let emptySha1 = try crypto.sha1Sync(of: bytes.empty)
  if (crypto.encodeBase64(of: emptySha1) != "2jmj7l5rSw0yVb/vlWAYkK/YBwk=") {
    return Ok(1)
  }

  let emptySha256 = try crypto.sha256Sync(of: bytes.empty)
  if (crypto.encodeBase64(of: emptySha256) != "47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU=") {
    return Ok(2)
  }

  let hundredA = bytes.fromUtf8(
    of: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
  )
  let multiBlock = try await crypto.sha256(of: hundredA)
  if (crypto.encodeBase64(of: multiBlock) != "KBZZeIjkoNOja4K4MxarMmgOuPAPjNO5BNaBJG0oWg4=") {
    return Ok(3)
  }

  let longKey = bytes.fromUtf8(
    of: "kkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkk",
  )
  let normalizedHmac = try crypto.hmacSha256Sync(key: longKey, data: bytes.empty)
  if (crypto.encodeBase64(of: normalizedHmac) != "1Gdhdo7jyGT8dsCLPXPICShTrj/voBuZCWPfotVuczQ=") {
    return Ok(4)
  }

  let extended = try await crypto.pbkdf2Sha256(
    password: bytes.fromUtf8(of: "password"),
    salt: bytes.fromUtf8(of: "salt"),
    iterations: 2,
    keyLength: 40,
  )
  if (crypto.encodeBase64(of: extended) != "rk0Mla9rRtMtCt/5KPBt0CowP47zwlHf1uLYWpVHTEODBlGvy1yGLw==") {
    return Ok(5)
  }

  let salt = bytes.fromUtf8(of: "salt")
  let synchronous = try crypto.pbkdf2Sha256Sync(
    password: bytes.fromUtf8(of: "password"),
    salt,
    iterations: 2,
    keyLength: 40,
  )
  if (synchronous != extended) {
    return Ok(6)
  }

  let longPassword = try crypto.pbkdf2Sha256Sync(password: longKey, salt, iterations: 2, keyLength: 64)
  if (crypto.encodeBase64(of: longPassword) != "LBNXZIAJFJ9X5NVUTDQ1u8qHprIxMA+jq7Kom1D1bsPrPiLOgmfg/gyyUFsCGN9ZqJnr1Yi3ZSD+EhEz6HMr3w==") {
    return Ok(7)
  }

  let noIterations = match crypto.pbkdf2Sha256Sync(password: longKey, salt, iterations: 0, keyLength: 32) {
    Ok(_) => "",
    Err(error) => error.message,
  }
  if (noIterations != "crypto.pbkdf2Sha256Sync: iterations must be between 1 and 1000000") {
    return Ok(8)
  }

  return Ok(0)
}
