import "file:./ui_alias_is_not_framework_lib.uno" as ui

export function main(): Int {
  return ui.node(of: [1, 2])
}
