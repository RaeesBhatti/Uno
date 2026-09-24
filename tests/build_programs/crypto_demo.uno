import "uno:bytes"
import "uno:crypto" as crypto
import { type CryptoError } from "uno:crypto"

export async function main(): AsyncResult<Int, CryptoError> {
  let urlBytes = bytes.fromIntList(of: [251, 255, 239])
  if (crypto.encodeBase64UrlUnpadded(of: urlBytes) != "-__v") {
    return Ok(8)
  }
  let urlRoundTrip = try crypto.decodeBase64UrlUnpadded(of: "-__v")
  if (bytes.toIntList(of: urlRoundTrip) != [251, 255, 239]) {
    return Ok(9)
  }
  if (match crypto.decodeBase64UrlUnpadded(of: "A") | Ok(_) => true | Err(_) => false) {
    return Ok(10)
  }
  if (match crypto.decodeBase64UrlUnpadded(of: "Zg==") | Ok(_) => true | Err(_) => false) {
    return Ok(11)
  }

  let sha1 = try await ("abc" |> bytes.fromUtf8 |> crypto.sha1)
  if (crypto.encodeBase64(of: sha1) != "qZk+NkcGgWq6PiVxeFDCbJzQ2J0=") {
    return Ok(7)
  }

  let sha = try await ("abc" |> bytes.fromUtf8 |> crypto.sha256)
  if (crypto.encodeBase64(of: sha) != "ungWv48Bz+pBQUDeXa4iI7ADYaOWF3qctBD/YfIAFa0=") {
    return Ok(1)
  }

  let hmac = try await crypto.hmacSha256(
    key: bytes.fromUtf8(of: "key"),
    data: bytes.fromUtf8(of: "The quick brown fox jumps over the lazy dog"),
  )
  if (crypto.encodeBase64(of: hmac) != "97yD9DBThCSxMpjmqm+xQ+9NWaFJRhdZl0edvC0aPNg=") {
    return Ok(2)
  }

  let derived = try await crypto.pbkdf2Sha256(
    password: bytes.fromUtf8(of: "password"),
    salt: bytes.fromUtf8(of: "salt"),
    iterations: 1,
    keyLength: 32,
  )
  if (crypto.encodeBase64(of: derived) != "Eg+2z/z4syxD5yJSVsT4N6hlSMkszDVICAWYfLcL4Xs=") {
    return Ok(3)
  }

  let decoded = try crypto.decodeBase64(of: "AQID")
  if (bytes.toIntList(of: decoded) != [1, 2, 3]) {
    return Ok(4)
  }

  let xored = try crypto.xor(left: bytes.fromIntList(of: [1, 2, 3]), right: bytes.fromIntList(of: [3, 2, 1]))
  if (bytes.toIntList(of: xored) != [2, 0, 2]) {
    return Ok(5)
  }

  let random = try crypto.randomBytes(count: 32)
  if (bytes.length(of: random) != 32) {
    return Ok(6)
  }

  return Ok(0)
}
