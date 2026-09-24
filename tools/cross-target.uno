#!/usr/bin/env -S ./bin/uno run
// UNO_TARGET_TRIPLE + file(1) arch (arm64 default, x86_64 non-default).
//
//   ./tools/cross-target.uno
//   ./tools/cross-target.uno ./bin/uno

import "file:./lib.uno" as lib
import "file:./gates.uno" as gates

export function main(): Int {
  let args = lib.scriptArgs(unused: 0)
  let uno = lib.resolveUnoFromArgs(args: args)
  if (lib.ensureUno(bin: uno) != 0) {
    return 2
  } else {
    return gates.crossTarget(uno: uno)
  }
}
