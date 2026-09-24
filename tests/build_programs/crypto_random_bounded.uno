import "uno:bytes" as bytes
import "uno:crypto" as crypto

export function main(): Int {
  return match crypto.randomBytes(count: 1048576) {
    Err(_) => 1,
    Ok(value) => bytes.length(of: value) == 1048576 ? 0 : 2,
  }
}
