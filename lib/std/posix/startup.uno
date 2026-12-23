// Bootstrap compatibility only: compilers built before the move to
// posix:internal/startup require this file and call these two symbols. Delete
// it once the checked-in seed compiler (bin/uno) is rebuilt. Importing it from
// outside the standard library is E0318.

import "posix:internal/startup" as startup
import { type VoidPointer } from "posix:internal/startup"

function managedProgramThread(context: VoidPointer): VoidPointer {
  return startup.managedProgramThread(context: context)
}

function run(unused: Int): Int {
  return startup.run(unused: unused)
}
