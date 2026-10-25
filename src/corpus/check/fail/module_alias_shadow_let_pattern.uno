// E0422 (§4.1): a `let` pattern binder may not rebind an imported module alias.
import "uno:string"

type Named = Named(string: String)

export function main(): Int {
  let Named(string) = Named(string: "x")
  return if (string == "x") { produce 0 } else { produce 1 }
}
