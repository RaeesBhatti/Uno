import { type OutOfRange } from "uno:core"
import "uno:u8"
export function main(): Result<Int, OutOfRange> {
  let value = try u8.fromInt(of: 7)
  return Ok(u8.toInt(of: value))
}
