// E0422 (§4.1): a `let` may not rebind an imported module alias.
import "uno:list"

export function main(): Int {
  let list = [1, 2]
  return match list { [] => 0, _ => 1 }
}
