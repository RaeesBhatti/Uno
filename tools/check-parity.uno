#!/usr/bin/env -S ./bin/uno run
// Frozen check accept/reject corpus (host oracle optional).
//
//   ./tools/check-parity.uno
//   ./tools/check-parity.uno ./bin/uno

import "file:./lib.uno" as lib
import "file:./gates.uno" as gates

export function main(): Int {
  let args = lib.scriptArgs(unused: 0)
  let uno = lib.resolveUnoFromArgs(args: args)
  if (lib.ensureUno(bin: uno) != 0) {
    return 2
  } else {
    return gates.checkParity(uno: uno)
  }
}
