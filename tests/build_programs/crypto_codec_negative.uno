import "uno:bytes" as bytes
import "uno:crypto" as crypto

type DecodeOutcome =
  | Rejected
  | Accepted

function decodeOutcome(value: String): DecodeOutcome {
  return match crypto.decodeBase64(of: value) | Ok(_) => Accepted | Err(_) => Rejected
}

export function main(): Int {
  let one = bytes.fromIntList(of: [102])
  let two = bytes.fromIntList(of: [102, 111])
  let three = bytes.fromIntList(of: [102, 111, 111])

  return crypto.encodeBase64(of: one) == "Zg==" && crypto.encodeBase64(of: two) == "Zm8=" && crypto.encodeBase64(of: three) == "Zm9v" && decodeOutcome(value: "A") == Rejected && decodeOutcome(value: "=AAA") == Rejected && decodeOutcome(value: "AA=A") == Rejected && decodeOutcome(value: "AAAA====") == Rejected ? 0 : 1
}
