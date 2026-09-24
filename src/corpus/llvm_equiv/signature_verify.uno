import "uno:bytes"
import "uno:crypto" as crypto
import { type CryptoError, Ed25519 } from "uno:crypto"

export function main(): Int {
  return match verifiesVector(unused: 0) {
    Err(_) => 1,
    Ok(false) => 5,
    Ok(true) => 42,
  }
}

function verifiesVector(unused: Int): Result<Bool, CryptoError> {
  let spki = try crypto.decodeBase64(
    of: "MCowBQYDK2VwAyEA11qYAYKxCrfVS/7TyWQHOg7hcvPapiMlrwIaaPcHURo=",
  )
  let signature = try crypto.decodeBase64(
    of: "5VZDAMNgrHKQhuLMgG6CioSHfx645dl02HPgZSJJAVVfuIIVkKM7rMYeOXAc+bRr0lv18FlbviRlUUFDjnoQCw==",
  )
  let valid = try crypto.verifySignatureSync(
    algorithm: Ed25519,
    subjectPublicKeyInfo: spki,
    message: bytes.empty,
    signature: signature,
  )
  let invalid = try crypto.verifySignatureSync(
    algorithm: Ed25519,
    subjectPublicKeyInfo: spki,
    message: bytes.fromUtf8(of: "changed"),
    signature: signature,
  )
  let observed = match unused + 0 | Ok(_) => valid | Err(_) => valid
  return Ok(if (observed) { produce !invalid } else { produce false })
}
