import "posix:compress/gzip" as gzip
import { GzipLevel } from "posix:compress/gzip"
import "uno:bytes" as bytes

export function main(): Int {
  let forged = GzipLevel(value: 0)
  return match gzip.compress(bytes: bytes.empty, level: forged) | Ok(_) => 0 | Err(_) => 1
}
