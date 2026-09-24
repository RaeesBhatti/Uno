#!/usr/bin/env -S ./bin/uno run
// POSIX dict/bytes/json corpus (no JS).
//
//   ./tools/stdlib.uno
//   ./tools/stdlib.uno ./bin/uno

import "file:./lib.uno" as lib
import "file:./gates.uno" as gates

export function main(): Int {
  let args = lib.scriptArgs(unused: 0)
  let uno = lib.resolveUnoFromArgs(args: args)
  if (lib.ensureUno(bin: uno) != 0) {
    return 2
  } else {
    return gates.stdlibPosix(uno: uno)
  }
}
