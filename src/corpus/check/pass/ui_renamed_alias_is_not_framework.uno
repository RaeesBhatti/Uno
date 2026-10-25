import "file:./ui_alias_is_not_framework_lib.uno" as utility

export function main(): Int {
  return utility.node(of: [1, 2])
}
