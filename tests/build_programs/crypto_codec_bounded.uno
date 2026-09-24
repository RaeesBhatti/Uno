import "uno:bytes" as bytes
import "uno:crypto" as crypto

export function main(): Int {
  return match crypto.randomBytes(count: 1048576) {
    Err(_) => 1,
    Ok(input) => match input |> crypto.encodeBase64 |> crypto.decodeBase64 {
      Err(_) => 2,
      Ok(decoded) => bytes.length(of: decoded) == 1048576 ? 0 : 3,
    },
  }
}
