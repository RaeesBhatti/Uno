import "web:crypto"
import { type CryptoError } from "web:crypto"

export async function main(): AsyncResult<Int, CryptoError> {
  return match await crypto.sha256Hex(of: "abc") {
    Err(error) => Err(error),
    Ok(hex) => if (hex == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad") {
      produce Ok(0)
    } else {
      produce Ok(1)
    },
  }
}
