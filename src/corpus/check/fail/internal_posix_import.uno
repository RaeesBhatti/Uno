// E0318: a named type import does not get past the `internal/` wall either.
import { type =Kernel } from "posix:internal/reactor_kernel"

export function main(): Int {
  return 0
}
