// E0422 (§4.1): a lambda parameter may not rebind an imported module alias.
import "uno:list"
import "uno:string"

export function main(): Int {
  let lengths = list.map(over: ["a"], transform: (string: String) => string == "a" ? 1 : 0)
  return match lengths { [one] => one, _ => 0 }
}
