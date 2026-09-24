// E0418: named type import of a linear type must be spelled `type =File`.
import "file:./../pass/linear_import_lib.uno" as lib
import { type File } from "file:./../pass/linear_import_lib.uno"

function main(): Int {
  let =file = lib.open(seed: 1)
  return lib.close(file: file, seed: 0)
}
