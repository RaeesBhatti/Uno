// E0318: `internal/` modules are private to the standard library.
import "uno:internal/list_impl" as impl

export function main(): Int {
  return impl.length(of: [1])
}
