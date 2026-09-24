// E0419: imported linear type must still be consumed exactly once.
import "file:./../pass/linear_import_lib.uno" as lib
import { type =File } from "file:./../pass/linear_import_lib.uno"

function main(): Int {
  let =file = lib.open(seed: 1)
  return 0
}
