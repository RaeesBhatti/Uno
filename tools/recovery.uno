#!/usr/bin/env -S ./bin/uno run
// Parser recovery fail-fast suite (malformed sources must exit non-zero).
//
//   ./tools/recovery.uno
//   ./tools/recovery.uno ./bin/uno

import "file:./lib.uno" as lib
import "file:./gates.uno" as gates

export function main(): Int {
  let args = lib.scriptArgs(unused: 0)
  let uno = lib.resolveUnoFromArgs(args: args)
  if (lib.ensureUno(bin: uno) != 0) {
    return 2
  } else {
    return gates.recoveryFailfast(uno: uno)
  }
}
