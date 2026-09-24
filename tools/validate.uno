#!/usr/bin/env -S ./bin/uno run
// Run all selfhost gating suites against a compiler binary.
//
//   ./tools/validate.uno
//   ./tools/validate.uno ./bin/uno
//   UNO_BIN=./bin/uno ./tools/validate.uno

import "file:./lib.uno" as lib
import "file:./gates.uno" as gates

export function main(): Int {
  let args = lib.scriptArgs(unused: 0)
  let uno = lib.resolveUnoFromArgs(args: args)
  if (lib.ensureUno(bin: uno) != 0) {
    return 2
  } else {
    return gates.validate(uno: uno)
  }
}
