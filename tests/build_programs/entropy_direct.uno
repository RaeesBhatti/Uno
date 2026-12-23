import "uno:bytes" as bytes
import "posix:crypto/random" as random

export function main(): Int {
  let invalid = random.bytes(count: -1)
  let generated = random.bytes(count: 2097152)

  return match invalid {
    Ok(_) => 1,
    Err(_) => match generated | Err(_) => 2 | Ok(value) => bytes.length(of: value) == 2097152 ? 42 : 3,
  }
}
