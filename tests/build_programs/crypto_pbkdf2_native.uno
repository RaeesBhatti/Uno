import "uno:bytes" as bytes
import { type Bytes } from "uno:bytes"
import "uno:crypto" as crypto
import { type CryptoError } from "uno:crypto"
import "posix:io" as io

type Vector = Vector(name: String, password: Bytes, salt: Bytes, iterations: Int, keyLength: Int)

async function vectors(remaining: List<Vector>): AsyncResult<Int, CryptoError> {
  return match remaining {
    [] => Ok(0),
    [vector, ...rest] => {
      let derived = try await crypto.pbkdf2Sha256(
        password: vector.password,
        salt: vector.salt,
        iterations: vector.iterations,
        keyLength: vector.keyLength,
      )
      io.print(message: vector.name + "=" + crypto.encodeBase64(of: derived))
      produce await vectors(remaining: rest)
    },
  }
}

export async function main(): AsyncResult<Int, CryptoError> {
  let password = bytes.fromUtf8(of: "password")
  let salt = bytes.fromUtf8(of: "salt")
  return await vectors(remaining: [
    Vector(name: "one", password: password, salt: salt, iterations: 1, keyLength: 32),
    Vector(name: "two", password: password, salt: salt, iterations: 2, keyLength: 40),
    Vector(name: "4096", password: password, salt: salt, iterations: 4096, keyLength: 32),
    Vector(name: "unicode", password: bytes.fromUtf8(of: "pässwörd🔑"), salt: bytes.fromUtf8(of: "sält🧂"), iterations: 2, keyLength: 33),
    Vector(name: "nul", password: bytes.fromIntList(of: [112, 97, 115, 115, 0, 119, 111, 114, 100]), salt: bytes.fromIntList(of: [115, 97, 0, 108, 116]), iterations: 2, keyLength: 32),
    Vector(name: "empty", password: bytes.empty, salt: bytes.empty, iterations: 1, keyLength: 32),
    Vector(name: "empty-salt", password: password, salt: bytes.empty, iterations: 2, keyLength: 31),
    Vector(name: "empty-password", password: bytes.empty, salt: salt, iterations: 2, keyLength: 1),
    Vector(name: "long-password", password: bytes.fromUtf8(of: "kkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkk"), salt: salt, iterations: 2, keyLength: 64),
    Vector(name: "maximum-key", password: password, salt: salt, iterations: 1, keyLength: 1024),
    Vector(name: "dashboard", password: bytes.fromUtf8(of: "correct-horse-dashboard"), salt: bytes.fromIntList(of: [7,7,7,7,7,7,7,7,7,7,7,7,7,7,7,7,7,7,7,7,7,7,7,7,7,7,7,7,7,7,7,7]), iterations: 100000, keyLength: 32),
  ])
}
