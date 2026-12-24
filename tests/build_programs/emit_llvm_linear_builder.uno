import "uno:string" as string
import "file:../../src/emit_llvm.uno" as llvm
import { LoadedModule, SourceImplementation } from "file:../../src/modules.uno"
import { LinuxX64 } from "file:../../src/target.uno"
import {
  type Module,
  Module,
  DFunction,
  EInt,
  TEHole,
  Exported,
} from "file:../../src/ast.uno"
import { No } from "file:../../src/util.uno"
import { Span } from "file:../../src/diag.uno"

let nowhere: Span = Span(start: 0, end: 0)

function fixtureModule(): Module {
  return Module(
    imports: [],
    decls: [
      DFunction(
        name: "main",
        generics: [],
        params: [],
        ret: TEHole,
        body: [EInt(value: 42, span: nowhere)],
        exported: Exported,
        isAsync: No,
        span: nowhere,
      ),
    ],
  )
}

export function main(): Int {
  let output = llvm.emitProgram(
    mods: [LoadedModule(
      path: "fixture.uno",
      source: "",
      module: fixtureModule(),
      webImplementation: SourceImplementation,
    )],
    entryPath: "fixture.uno",
    selectedTarget: LinuxX64,
  )
  return string.contains(of: output, substring: "ret %UnoVal { i64 1, i64 42 }")
    && string.contains(of: output, substring: "define i32 @main") ? 42 : 1
}
