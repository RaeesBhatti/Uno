// E0318: a `file:` path reaches the same private module as its specifier.
import "file:../../../../lib/std/uno/internal/list_impl.uno" as impl

export function main(): Int {
  return impl.length(of: [1])
}
