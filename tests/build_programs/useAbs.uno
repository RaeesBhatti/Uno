import "file:./userid.uno"
import { type UserId } from "file:./userid.uno"
import "uno:log"

export function main(): Int {
  let x = userid.wrap(of: 1)
  if (!(userid.unwrap(of: x) == 1)) {
    panic("assertion failed")
  }

  log.info(message: "abs ok")
  return 0
}
