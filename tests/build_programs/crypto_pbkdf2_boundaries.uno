import "uno:bytes" as bytes
import "uno:crypto" as crypto
import { type CryptoError } from "uno:crypto"
import "posix:env" as env

type Limit = Limit(iterations: Int, keyLength: Int, message: String)

async function limits(remaining: List<Limit>): AsyncResult<Int, CryptoError> {
  return match remaining {
    [] => Ok(0),
    [limit, ...rest] => {
      let rejected = match await crypto.pbkdf2Sha256(
        password: bytes.empty, salt: bytes.empty,
        iterations: limit.iterations, keyLength: limit.keyLength,
      ) {
        Ok(_) => false,
        Err(error) => error.message == "crypto.pbkdf2Sha256: " + limit.message,
      }
      if (rejected) {
        produce await limits(remaining: rest)
      } else {
        produce Ok(1)
      }
    },
  }
}

type Expectation =
  | ExpectFailure
  | ExpectKey

async function repeat(remaining: Int, expected: Expectation): AsyncResult<Int, CryptoError> {
  if (remaining == 0) {
    return Ok(0)
  }
  let matched = match await crypto.pbkdf2Sha256(
    password: bytes.fromUtf8(of: "private-test-password-must-not-be-logged"),
    salt: bytes.empty, iterations: 1, keyLength: 1024,
  ) {
    Ok(value) => expected == ExpectKey && bytes.length(of: value) == 1024,
    Err(error) => expected == ExpectFailure && error.message != "",
  }
  if (!matched) {
    return Ok(2)
  }
  let next = match remaining - 1 | Ok(value) => value | Err(_) => panic("invalid repeat count")
  return await repeat(remaining: next, expected: expected)
}

export async function main(): AsyncResult<Int, CryptoError> {
  return match env.get(name: "UNO_PBKDF2_TEST_MODE") {
    Some("failure") => await repeat(remaining: 1024, expected: ExpectFailure),
    Some("repeat") => await repeat(remaining: 1024, expected: ExpectKey),
    None => {
      let checked = try await limits(remaining: [
        Limit(iterations: 0, keyLength: 32, message: "iterations must be between 1 and 1000000"),
        Limit(iterations: -1, keyLength: 32, message: "iterations must be between 1 and 1000000"),
        Limit(iterations: 1000001, keyLength: 32, message: "iterations must be between 1 and 1000000"),
        Limit(iterations: 1, keyLength: 0, message: "keyLength must be between 1 and 1024"),
        Limit(iterations: 1, keyLength: -1, message: "keyLength must be between 1 and 1024"),
        Limit(iterations: 1, keyLength: 1025, message: "keyLength must be between 1 and 1024"),
      ])
      if (checked != 0) {
        produce Ok(checked)
      } else {
        let large = try crypto.randomBytes(count: 67108864)
        let oversized = bytes.concat(left: large, right: bytes.fromIntList(of: [0]))
        let passwordRejected = match await crypto.pbkdf2Sha256(password: oversized, salt: bytes.empty, iterations: 1, keyLength: 32) | Err(_) => true | Ok(_) => false
        let saltRejected = match await crypto.pbkdf2Sha256(password: bytes.empty, salt: oversized, iterations: 1, keyLength: 32) | Err(_) => true | Ok(_) => false
        produce Ok(passwordRejected && saltRejected ? 0 : 3)
      }
    },
    Some(_) => Ok(4),
  }
}
