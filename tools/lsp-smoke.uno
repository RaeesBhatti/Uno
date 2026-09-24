#!/usr/bin/env -S ./bin/uno run
// LSP publishDiagnostics smoke (unbound vs clean).
//
//   ./tools/lsp-smoke.uno
//   ./tools/lsp-smoke.uno ./bin/uno

import "file:./lib.uno" as lib
import "file:./gates.uno" as gates

export function main(): Int {
  let args = lib.scriptArgs(unused: 0)
  let uno = lib.resolveUnoFromArgs(args: args)
  if (lib.ensureUno(bin: uno) != 0) {
    return 2
  } else {
    return gates.lspSmoke(uno: uno)
  }
}
