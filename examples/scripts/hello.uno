#!/usr/bin/env uno
// POSIX shebang script: typecheck + compile + run.
import "posix:io"
import "posix:env"
import "uno:list"

export function main(): Int {
  let argv = env.args(unused: 0)
  io.print(message: "hello from Uno script")
  return match list.tail(of: argv) {
    None => 0,
    Some(rest) => match list.head(of: rest) {
      None => 0,
      Some(a) => {
        io.print(message: "arg0=" + a)
        produce 0
      },
    },
  }
}
