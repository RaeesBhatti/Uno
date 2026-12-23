// The two modules of one package share declarations through `pkg:` and through
// the package's own relative imports.
import "pkg:postgres/client" as client
import "pkg:postgres/wire" as wire
import { type Parameter, TextParameter } from "pkg:postgres/wire"

function parameters(name: String): List<Parameter> {
  return [TextParameter(value: name)]
}

export function main(): Int {
  return match wire.simpleQuery(sql: "SELECT 1") | Ok(_) => 0 | Err(_) => 1
}
