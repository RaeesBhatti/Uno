import "uno:string" as string
import "file:../../src/emit_llvm.uno" as llvm
import {
  type Module,
  Module,
  DFunction,
  EInt,
  TEHole,
} from "file:../../src/ast.uno"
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
        exported: true,
        isAsync: false,
        span: nowhere,
      ),
    ],
  )
}

export function main(): Int {
  let output = llvm.emitModule(
    module: fixtureModule(),
    sourcePath: "fixture.uno",
  )
  return string.contains(of: output, fragment: "ret %UnoVal { i64 1, i64 42 }")
    && string.contains(of: output, fragment: "define i32 @main") ? 42 : 1
}
