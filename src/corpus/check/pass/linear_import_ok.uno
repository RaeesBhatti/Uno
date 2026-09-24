// R-LINEAR: linear type declared in another module is recognized and enforced.
import "file:./linear_import_lib.uno" as lib
import { type =File } from "file:./linear_import_lib.uno"

function main(): Int {
  let =file = lib.open(seed: 1)
  return lib.close(file: file, seed: 0)
}
