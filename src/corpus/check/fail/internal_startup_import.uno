// E0318: `posix:startup` exists only for bootstrapping from older compilers.
import "posix:startup" as startup

export function main(): Int {
  return 0
}
