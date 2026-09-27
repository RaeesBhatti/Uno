import "uno:option"

export function main(): Int {
  return option.toBool(of: Some(1)) ? 1 : 0
}
