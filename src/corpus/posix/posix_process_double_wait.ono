// A managed POSIX process is a linear authority: it cannot be waited twice.
import "posix:process"
import { type =Process, BlockUntilExit } from "posix:process"

function invalid(processValue: =Process): Int {
  let =first = process.wait(process: processValue, mode: BlockUntilExit)
  let =second = process.wait(process: processValue, mode: BlockUntilExit)
  first
  second
  return 0
}

export function main(): Int {
  return 0
}
