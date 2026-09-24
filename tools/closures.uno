#!/usr/bin/env -S ./bin/uno run
// Higher-order / capture corpus (expect exit 42).
//
//   ./tools/closures.uno
//   ./tools/closures.uno ./bin/uno

import "file:./lib.uno" as lib
import "file:./gates.uno" as gates

export function main(): Int {
  let args = lib.scriptArgs(unused: 0)
  let uno = lib.resolveUnoFromArgs(args: args)
  if (lib.ensureUno(bin: uno) != 0) {
    return 2
  } else {
    return gates.closures(uno: uno)
  }
}
