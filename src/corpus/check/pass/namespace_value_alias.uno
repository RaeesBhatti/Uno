import "file:./namespace_alias_model.uno" as dependency
export function main(): Int {
  let alias = dependency
  return match alias.value(input: 7) { None => 0, Some(value) => value }
}
