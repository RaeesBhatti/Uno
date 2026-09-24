import "uno:bytes" as bytes
import "posix:entropy" as entropy

export function main(): Int {
  let invalid = entropy.bytes(count: -1)
  let generated = entropy.bytes(count: 2097152)

  return match invalid {
    Ok(_) => 1,
    Err(_) => match generated | Err(_) => 2 | Ok(value) => bytes.length(of: value) == 2097152 ? 42 : 3,
  }
}
