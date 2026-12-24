type Flags =
  | Flags(values: List<Bool>)

export function main(): Int {
  let flags = Flags(values: [])
  return flags.values == [] ? 0 : 1
}
