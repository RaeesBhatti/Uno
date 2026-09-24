#!/usr/bin/env -S ./bin/uno run
// llvm_equiv golden exits (seed-only, no host).
//
//   ./tools/llvm-smoke.uno
//   ./tools/llvm-smoke.uno ./bin/uno

import "file:./lib.uno" as lib
import "file:./gates.uno" as gates

export function main(): Int {
  let args = lib.scriptArgs(unused: 0)
  let uno = lib.resolveUnoFromArgs(args: args)
  if (lib.ensureUno(bin: uno) != 0) {
    return 2
  } else {
    return gates.llvmSelfSmoke(uno: uno)
  }
}
