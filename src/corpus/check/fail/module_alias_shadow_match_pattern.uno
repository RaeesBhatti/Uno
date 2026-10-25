// E0422 (§4.1): a match-arm binder may not rebind an imported module alias.
import "uno:string"

function first(value: Option<String>): Int {
  return match value { Some(string) => if (string == "") { produce 0 } else { produce 1 }, None => 2 }
}

export function main(): Int { return first(value: Some("a")) }
