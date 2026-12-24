export function main(): Int {
  let flags: List<Bool> = [true, Some(1)]
  return inspect(flags) == "" ? 1 : 0
}
